import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_flow.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_providers.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_settings.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import "package:cave_restaurants/features/restaurant/table_session.dart";

import 'dart:io';
import 'dart:async';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:flutter/material.dart';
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
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_ui.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

const _cashier = UserSession(
  id: 1,
  username: 'fake',
  displayName: 'Fake',
  role: 'cashier',
);
const _other = UserSession(
  id: 2,
  username: 'other',
  displayName: 'Other',
  role: 'cashier',
);
const _pending = IngredientCheckoutRecovery(
  requestKey: 'frozen-original',
  userId: 1,
  amount: '4.00',
  currencyCode: 'USD',
  itemsSummary: 'Frozen bread × 2',
);
const _receipt = OrderEntity(
  id: 7,
  receiptNumber: 'R7',
  userId: 1,
  subtotal: 4,
  discountAmount: 0,
  taxAmount: 0,
  totalAmount: 4,
  paidAmount: 4,
  dueAmount: 0,
  currencyCode: 'USD',
  exchangeRate: 1,
  paymentMethod: 'cash',
  status: 'completed',
  createdAt: '2026-11-13',
);

class _Adapter extends LocalIngredientCheckoutAdapter {
  _Adapter(UserSession? Function() actor) : super(currentUser: actor);
  @override
  bool get enabled => true;
  IngredientCheckoutRecovery? unresolved = _pending;
  bool actualJournal = false;
  IngredientPaymentRecovery? journalOverride;
  @override
  Future<IngredientPaymentRecovery?> paymentJournal() async =>
      journalOverride ?? (actualJournal ? await super.paymentJournal() : null);
  int reads = 0, resumes = 0;
  final keys = <String>[];
  @override
  Future<IngredientCheckoutRecovery?> pending() async {
    reads++;
    if (currentUser()?.id != 1) throw StateError('CHECKOUT_ACTOR_CHANGED');
    return unresolved;
  }

  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async {
    if (currentUser()?.id != 1 ||
        unresolved?.requestKey != expectedRequestKey) {
      throw StateError('CHECKOUT_ATTEMPT_CHANGED');
    }
    resumes++;
    keys.add(expectedRequestKey);
    unresolved = null;
    return _receipt;
  }
}

class _DelayedTabs extends TableTabService {
  final loadResult = Completer<List<CartItem>>();
  int loads = 0;
  @override
  Future<List<CartItem>> load(String table) {
    loads++;
    return loads == 1 ? loadResult.future : Future.value(const []);
  }
}

class _DisplaySettings extends CustomerDisplaySettingsStore {
  @override
  Future<CustomerDisplaySettings> load() async =>
      const CustomerDisplaySettings(enabled: true);
}

void main() {
  late Directory temp;
  late ProviderContainer container;
  bool containerDisposed = false;
  late _Adapter adapter;
  late TableTabService tabs;
  final published = <DisplaySnapshot>[];
  late CustomerDisplayFlow displayFlow;
  setUp(() async {
    containerDisposed = false;
    published.clear();
    displayFlow = CustomerDisplayFlow(publish: published.add);
    temp = await Directory.systemTemp.createTemp('restaurants_cashier_ui_');
    PathProviderPlatform.instance = _Paths(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    adapter = _Adapter(() => container.read(currentUserProvider));
    tabs = TableTabService();
    container = ProviderContainer(
      overrides: [
        customerDisplayAvailableProvider.overrideWithValue(true),
        customerDisplayFlowProvider.overrideWithValue(displayFlow),
        customerDisplaySettingsProvider.overrideWith(
          (ref) => CustomerDisplaySettingsNotifier(store: _DisplaySettings()),
        ),
        ingredientCashierEnabledProvider.overrideWithValue(true),
        ingredientCashierAdapterProvider.overrideWithValue(adapter),
        ingredientCashierTableServiceProvider.overrideWith((ref) => tabs),
      ],
    );
    container.read(currentUserProvider.notifier).state = _cashier;
  });
  tearDown(() async {
    displayFlow.dispose();
    if (!containerDisposed) container.dispose();
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });
  Future<void> mount(
    WidgetTester tester, {
    Key? key,
    String? table,
    bool settle = true,
    bool tickerEnabled = true,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: Scaffold(
            body: WorkspaceScope(
              navigate: (_) {},
              child: TickerMode(
                enabled: tickerEnabled,
                child: PosScreen(key: key, table: table),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  testWidgets(
    'committed receipt thanks only on active cashier and once across checks',
    (tester) async {
      final basis = IngredientCheckoutPayload(
        items: [],
        userId: 1,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
        decimalPlaces: 2,
        ingredientRecipeVersions: {},
      );
      adapter.journalOverride = IngredientPaymentRecovery(
        entry: IngredientPaymentJournalEntry({
          'request_key': _pending.requestKey,
          'actor_id': 1,
          'basis': basis.encode(),
          'final_payload': basis.encode(),
        }),
        basis: basis,
        summary: _pending,
        receipt: _receipt,
      );
      container.read(customerDisplaySettingsProvider);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      expect(container.read(customerDisplaySettingsProvider).enabled, true);
      await mount(tester, tickerEnabled: false);
      expect(find.text('Review recorded receipt'), findsOneWidget);
      expect(published.where((s) => s.stage == DisplayStage.thanks), isEmpty);
      await mount(tester, tickerEnabled: true);
      await tester.tap(find.text('Check recovery state'));
      await tester.pumpAndSettle();
      expect(
        published
            .where((s) => s.stage == DisplayStage.thanks)
            .map((s) => s.receiptNumber),
        ['R7'],
      );
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Check recovery state'));
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }
      expect(
        published.where((s) => s.stage == DisplayStage.thanks),
        hasLength(1),
      );
      container.read(currentUserProvider.notifier).state = _other;
      await tester.pumpAndSettle();
      expect(
        published.where((s) => s.stage == DisplayStage.thanks),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      displayFlow.dispose();
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    },
  );

  testWidgets(
    'real cashier exposes pending recovery with empty cart before tender',
    (tester) async {
      await mount(tester);
      expect(container.read(cartProvider), isEmpty);
      expect(find.textContaining('Frozen bread'), findsOneWidget);
      expect(find.byType(IngredientRecipeSelectionDialog), findsNothing);
      expect(adapter.resumes, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );
  testWidgets(
    'real cashier remount keeps original request, never auto resumes',
    (tester) async {
      await mount(tester, key: const ValueKey('first'));
      await mount(tester, key: const ValueKey('second'));
      expect(find.textContaining('Frozen bread'), findsOneWidget);
      expect(adapter.resumes, 0);
      expect(adapter.unresolved?.requestKey, 'frozen-original');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );
  testWidgets('real cashier hides another actors pending request', (
    tester,
  ) async {
    await mount(tester);
    container.read(currentUserProvider.notifier).state = _other;
    await tester.pumpAndSettle();
    expect(find.textContaining('Frozen bread'), findsNothing);
    expect(adapter.resumes, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    containerDisposed = true;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
  });

  testWidgets(
    'real cashier lifecycle resume rechecks unresolved key without paying',
    (tester) async {
      await mount(tester);
      final before = adapter.reads;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(adapter.reads, greaterThan(before));
      expect(adapter.resumes, 0);
      expect(adapter.unresolved?.requestKey, 'frozen-original');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );
  testWidgets(
    'reconciliation preserves unrelated cart until explicit review decision',
    (tester) async {
      const product = ProductEntity(
        id: 99,
        name: 'New unrelated cart',
        sku: 'new',
        barcode: '',
        costPrice: 1,
        sellPrice: 3,
        stockQty: 5,
        lowStockThreshold: 0,
        currencyCode: 'USD',
      );
      const newer = CartItem(product: product, qty: 1, unitPrice: 3);
      container.read(cartProvider.notifier).replaceAll([newer]);
      await mount(tester);
      await tester.tap(find.text('Retry / reconcile original checkout'));
      await tester.pumpAndSettle();
      expect(adapter.resumes, 1);
      expect(adapter.keys, ['frozen-original']);
      expect(container.read(cartProvider).single.product.id, 99);
      expect(find.text('Review recovered checkout'), findsOneWidget);
      await tester.tap(find.text('Review recovered checkout'));
      await tester.pumpAndSettle();
      expect(find.text('Start a new empty cart?'), findsOneWidget);
      await tester.tap(find.text('Keep for review'));
      await tester.pumpAndSettle();
      expect(container.read(cartProvider).single.product.id, 99);
      await mount(tester, key: const ValueKey('after-recovery'));
      expect(container.read(cartProvider).single.product.id, 99);
      expect(find.text('Review recovered checkout'), findsOneWidget);
      expect(adapter.resumes, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );

  testWidgets(
    'pending barrier prevents startup and cart autosave from resurrecting settled table',
    (tester) async {
      const product = ProductEntity(
        id: 99,
        name: 'Stale paid item',
        sku: 'stale',
        barcode: '',
        costPrice: 1,
        sellPrice: 3,
        stockQty: 5,
        lowStockThreshold: 0,
        currencyCode: 'USD',
      );
      const stale = CartItem(product: product, qty: 1, unitPrice: 3);
      await tester.runAsync(
        () => AppDatabase.instance.db.insert('table_tabs', {
          'table_name': 'T1',
          'items': '[]',
        }),
      );
      container.read(activeTableProvider.notifier).state = 'T1';
      container.read(cartProvider.notifier).replaceAll([stale]);
      adapter.unresolved = const IngredientCheckoutRecovery(
        requestKey: 'frozen-original',
        userId: 1,
        amount: '3.00',
        currencyCode: 'USD',
        itemsSummary: 'Stale paid item',
        tableNumber: 'T1',
      );
      await mount(tester, table: 'T2');
      container.read(cartProvider.notifier).replaceAll([stale, stale]);
      await tester.pumpAndSettle();
      final rows = await tester.runAsync(
        () => AppDatabase.instance.db.query(
          'table_tabs',
          where: 'table_name=?',
          whereArgs: ['T1'],
        ),
      );
      expect(rows!.single['items'], '[]');
      expect(container.read(activeTableProvider), 'T1');
      expect(adapter.resumes, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );

  testWidgets(
    'repeated recovered table review cannot overlap authoritative loads',
    (tester) async {
      final delayed = _DelayedTabs();
      tabs = delayed;
      adapter.unresolved = null;
      container.read(activeTableProvider.notifier).state = 'T1';
      container
          .read(ingredientCashierReviewProvider.notifier)
          .state = const IngredientCheckoutRecovery(
        requestKey: 'recorded',
        userId: 1,
        amount: '4',
        currencyCode: 'USD',
        itemsSummary: 'Recorded table',
        tableNumber: 'T1',
      );
      await mount(tester, table: 'T1');
      await tester.tap(find.text('Review recovered checkout'));
      await tester.pump();
      await tester.tap(find.text('Review recovered checkout'));
      await tester.pump();
      expect(delayed.loads, 1);
      expect(container.read(tableCheckoutBusyProvider), true);
      // A changed session makes the in-flight result stale. It cannot clear review.
      container.read(currentUserProvider.notifier).state = _other;
      delayed.loadResult.complete([]);
      await tester.pumpAndSettle();
      expect(
        container.read(ingredientCashierReviewProvider)?.requestKey,
        'recorded',
      );
      expect(container.read(tableCheckoutBusyProvider), false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );
  testWidgets(
    'earlier table-entry load cannot change cart after actor recovery gate',
    (tester) async {
      final delayed = _DelayedTabs();
      tabs = delayed;
      adapter.unresolved = null;
      await mount(tester, table: 'T1', settle: false);
      expect(delayed.loads, 1);
      container.read(currentUserProvider.notifier).state = _other;
      await tester.pump();
      const product = ProductEntity(
        id: 88,
        name: 'Old session result',
        sku: 'old',
        barcode: '',
        costPrice: 1,
        sellPrice: 3,
        stockQty: 5,
        lowStockThreshold: 0,
        currencyCode: 'USD',
      );
      delayed.loadResult.complete([
        const CartItem(product: product, qty: 1, unitPrice: 3),
      ]);
      await tester.pumpAndSettle();
      expect(container.read(cartProvider), isEmpty);
      expect(container.read(activeTableProvider), isNull);
      container.read(currentUserProvider.notifier).state = _cashier;
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      expect(delayed.loads, 2);
      expect(container.read(activeTableProvider), 'T1');
      expect(container.read(cartProvider), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      containerDisposed = true;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
    },
  );
  testWidgets(
    'durable unpaid journal survives empty-cart fresh provider and SQLite reopen',
    (tester) async {
      late String key;
      adapter.actualJournal = true;
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        await db.update('shop_profile', {'track_stock': 0}, where: 'id=1');
        final id = await db.insert('products', {
          'name': 'Journal tea',
          'sku': 'journal-tea',
          'barcode': '',
          'sell_price': 2,
        });
        final tea = ProductEntity.fromMap(
          (await db.query('products', where: 'id=?', whereArgs: [id])).single,
        );
        final ingredients = RestaurantIngredientService(db);
        final flour = await ingredients.createIngredient(
          'Journal flour',
          IngredientMeasure.mass,
        );
        await ingredients.recordMovement(
          ingredientId: flour,
          delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
          reason: IngredientMovementReason.opening,
          sourceReference: 'fake opening',
          idempotencyKey: 'journal-opening',
        );
        final recipe = await ingredients.createRecipeVersion(id, [
          IngredientRecipeLine(
            ingredientId: flour,
            quantity: IngredientQuantity.parse('25', IngredientUnit.gram),
          ),
        ]);
        final entry = await adapter.beginTender(
          IngredientCheckoutPayload(
            items: [CartItem(product: tea, qty: 2, unitPrice: 2)],
            userId: 1,
            discountAmount: 0,
            taxAmount: 0,
            paidAmount: 0,
            paymentMethod: 'cash',
            currencyCode: 'USD',
            exchangeRate: 1,
            decimalPlaces: 2,
            ingredientRecipeVersions: {id: recipe},
          ),
        );
        key = entry.requestKey;
      });
      await mount(tester, key: const ValueKey('durable-first'));
      expect(find.text('Durable payment review'), findsOneWidget);
      expect(find.textContaining('Journal tea'), findsOneWidget);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(adapter.resumes, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
      });
      container.dispose();
      container = ProviderContainer(
        overrides: [
          ingredientCashierEnabledProvider.overrideWithValue(true),
          ingredientCashierAdapterProvider.overrideWithValue(adapter),
          ingredientCashierTableServiceProvider.overrideWith((ref) => tabs),
        ],
      );
      container.read(currentUserProvider.notifier).state = _cashier;
      await mount(tester, key: const ValueKey('durable-reopened'));
      expect(container.read(ingredientCashierUncertainProvider), false);
      expect(container.read(cartProvider), isEmpty);
      expect(find.text('Durable payment review'), findsOneWidget);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      await tester.runAsync(() async {
        expect((await adapter.paymentJournal())!.entry.requestKey, key);
      });
      container.read(currentUserProvider.notifier).state = _other;
      await tester.pumpAndSettle();
      expect(find.textContaining('Journal tea'), findsNothing);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      container.read(currentUserProvider.notifier).state = _cashier;
      // Alternate native SQLite completion and Flutter microtasks across both
      // the stale actor read and its queued latest-actor refresh.
      for (var i = 0; i < 10; i++) {
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        });
      }
      await tester.pumpAndSettle();
      expect(find.text('Durable payment review'), findsOneWidget);
      expect(adapter.resumes, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
