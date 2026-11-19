import 'dart:async';
import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/table_tab_service.dart';
import 'package:cave_restaurants/features/restaurant/table_session.dart';
import 'dart:io';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_attempt.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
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
  tableNumber: 'A',
);

class _TenderAdapter extends LocalIngredientCheckoutAdapter {
  _TenderAdapter(UserSession? Function() actor) : super(currentUser: actor);
  @override
  bool get enabled => true;
  int prepares = 0, resumes = 0, begins = 0, reviews = 0;
  bool failBegin = false;
  IngredientPaymentJournalEntry? journal;
  IngredientCheckoutPayload? unpaid;
  Completer<OrderEntity>? resumeGate;
  Completer<void>? recipeGate;
  bool committed = false;
  bool failPrepare = false;
  IngredientCheckoutPayload? frozen;
  @override
  Future<IngredientCheckoutRecovery?> pending() async => null;
  @override
  Future<IngredientPaymentRecovery?> paymentJournal() async {
    if (journal == null) return null;
    if (currentUser()?.id != unpaid!.userId) throw StateError('actor changed');
    return IngredientPaymentRecovery(
      entry: journal!,
      basis: unpaid!,
      receipt: committed ? _receipt : null,
      summary: IngredientCheckoutRecovery(
        requestKey: journal!.requestKey,
        userId: unpaid!.userId,
        amount: '4.00',
        currencyCode: 'USD',
        itemsSummary: 'Frozen bread',
        tableNumber: unpaid!.tableNumber,
      ),
    );
  }

  @override
  Future<IngredientPaymentJournalEntry> beginTender(
    IngredientCheckoutPayload basis,
  ) async {
    begins++;
    expect(basis.paidAmount, 0);
    expect(basis.tenderRows, isEmpty);
    if (failBegin) throw StateError('fake begin disk failure');
    if (journal != null) throw StateError('unresolved journal');
    unpaid = basis;
    journal = IngredientPaymentJournalEntry({
      'request_key': 'fresh-key',
      'basis': IngredientPaymentJournal.basisOf(basis.encode()),
      'actor_id': basis.userId,
    });
    return journal!;
  }

  @override
  Future<IngredientCheckoutAttempt> recordTender({
    required String expectedRequestKey,
    required IngredientCheckoutPayload payload,
  }) async {
    expect(expectedRequestKey, journal!.requestKey);
    expect(IngredientPaymentJournal.basisOf(payload.encode()), journal!.basis);
    prepares++;
    frozen = payload;
    if (failPrepare) throw StateError('fake disk failure');
    journal = IngredientPaymentJournalEntry({
      ...journal!.row,
      'final_payload': payload.encode(),
    });
    return IngredientCheckoutAttempt(
      requestKey: expectedRequestKey,
      scope: 'local-register',
      payload: payload.encode(),
    );
  }

  @override
  Future<OrderEntity?> reconcilePaymentReceipt({
    required String expectedRequestKey,
  }) async {
    expect(expectedRequestKey, journal!.requestKey);
    return committed ? _receipt : null;
  }

  @override
  Future<void> declareNoCash({
    required String expectedRequestKey,
    required String reason,
  }) async {
    expect(expectedRequestKey, journal!.requestKey);
    expect(journal!.finalPayload, isNull);
    expect(reason.trim(), isNotEmpty);
    journal = null;
  }

  @override
  Future<void> reviewReceipt({
    required String expectedRequestKey,
    required int orderId,
    required String reason,
  }) async {
    expect(expectedRequestKey, journal!.requestKey);
    expect(committed, true);
    expect(orderId, _receipt.id);
    expect(reason.trim(), isNotEmpty);
    reviews++;
    journal = null;
  }

  @override
  Future<Map<int, OrderStockSelection>> resolveStockSources(
    Set<int> ids,
  ) async => {
    for (final id in ids)
      id: const OrderStockSelection(
        OrderStockSource.recipe,
        recipeVersionId: 'recipe-v1',
      ),
  };
  @override
  Future<List<IngredientRecipeChoice>> recipes(Set<int> ids) async {
    await recipeGate?.future;
    return [
      const IngredientRecipeChoice(
        productId: 99,
        recipeId: 'recipe-v1',
        version: 1,
        summary: 'Flour 50 g per unit',
      ),
    ];
  }

  @override
  Future<IngredientCheckoutAttempt> prepare(
    IngredientCheckoutPayload draft,
    Map<int, String> recipes,
  ) async {
    prepares++;
    frozen = draft.withRecipes(recipes);
    if (failPrepare) throw StateError('fake disk failure');
    return IngredientCheckoutAttempt(
      requestKey: 'fresh-key',
      scope: 'local-register',
      payload: frozen!.encode(),
    );
  }

  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async {
    expect(expectedRequestKey, 'fresh-key');
    resumes++;
    if (resumeGate != null) return resumeGate!.future;
    committed = true;
    return _receipt;
  }
}

String tableName = 'A';
int tableSequence = 0;
void main() {
  late Directory temp;
  late ProviderContainer container;
  late _TenderAdapter adapter;
  bool disposed = false;
  bool widgetCleanupRegistered = false;
  setUp(() async {
    disposed = false;
    widgetCleanupRegistered = false;
    tableName = 'A${++tableSequence}';
    temp = await Directory.systemTemp.createTemp('restaurants_split_fake_');
    PathProviderPlatform.instance = _Paths(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await AppDatabase.instance.db.update('shop_profile', {
      'track_stock': 0,
    }, where: 'id=1');
    await AppDatabase.instance.db.insert('products', {
      'id': 99,
      'name': 'Frozen bread',
      'sku': 'fake',
      'barcode': '',
      'sell_price': 4,
      'cost_price': 1,
      'stock_qty': 5,
    });
    adapter = _TenderAdapter(() => container.read(currentUserProvider));
    container = ProviderContainer(
      overrides: [
        ingredientCashierEnabledProvider.overrideWithValue(true),
        ingredientCashierAdapterProvider.overrideWithValue(adapter),
        shiftFeatureEnabledProvider.overrideWith((ref) async => false),
      ],
    );
    container.read(currentUserProvider.notifier).state = _cashier;
    const product = ProductEntity(
      id: 99,
      name: 'Frozen bread',
      sku: 'fake',
      barcode: '',
      costPrice: 1,
      sellPrice: 4,
      stockQty: 5,
      lowStockThreshold: 0,
      currencyCode: 'USD',
    );
    container.read(cartProvider.notifier).replaceAll([
      const CartItem(product: product, qty: 2, unitPrice: 4),
    ]);
    await TableTabService().save(tableName, container.read(cartProvider));
  });
  tearDown(() async {
    if (!disposed) container.dispose();
    await AppDatabase.instance.close();
    expect(
      await temp.exists(),
      true,
      reason:
          'Owned fixture root must still exist after awaited database close',
    );
    await temp.delete(recursive: true);
  });
  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> mount(WidgetTester tester) async {
    if (!widgetCleanupRegistered) {
      widgetCleanupRegistered = true;
      // A failed assertion must still detach the live native widget tree before
      // suite teardown disposes its providers, closes SQLite or removes files.
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await drain(tester);
        if (!disposed) {
          container.dispose();
          disposed = true;
          await drain(tester);
        }
      });
    }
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
              child: PosScreen(table: tableName),
            ),
          ),
        ),
      ),
    );
    await drain(tester);
    expect(tester.takeException(), isNull, reason: "mount");
  }

  Future<void> waitForControl(
    WidgetTester tester,
    Finder control,
    String stage,
  ) async {
    for (var i = 0; i < 80 && control.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(control, findsOneWidget, reason: stage);
  }

  Future<void> chooseRecipe(WidgetTester tester) async {
    final pay = find.widgetWithIcon(FilledButton, Icons.payment);
    await waitForControl(
      tester,
      pay,
      'The loaded checkout must render its payment action.',
    );
    await tester.ensureVisible(pay);
    await tester.pump();
    await waitForControl(
      tester,
      pay.hitTestable(),
      'The table loading overlay must finish before payment.',
    );
    expect(tester.widget<FilledButton>(pay).onPressed, isNotNull);
    await tester.tap(pay.hitTestable());

    final dialog = find.byType(IngredientRecipeSelectionDialog);
    await waitForControl(
      tester,
      dialog,
      'Checkout must open the recipe selector.',
    );
    // The shell is mounted before _load finishes and builds the recipe rows.
    final flour = find.descendant(
      of: dialog,
      matching: find.textContaining('Flour'),
    );
    final gate = adapter.recipeGate;
    if (gate != null && !gate.isCompleted) {
      // Exercise the loading boundary deterministically rather than depending
      // on how quickly the native runner happens to resolve the choices.
      expect(flour, findsNothing);
      gate.complete();
    }
    await waitForControl(
      tester,
      flour.hitTestable(),
      'The loaded selector must offer Flour.',
    );
    await tester.tap(flour.hitTestable());
    await tester.pump();
    final use = find.descendant(
      of: dialog,
      matching: find.text('Use selected versions'),
    );
    await waitForControl(
      tester,
      use.hitTestable(),
      'The selected recipe must be usable.',
    );
    await tester.tap(use.hitTestable());
    // Tender appears only after native SQLite completes pre-tender persistence.
    await waitForControl(
      tester,
      find.text('Confirm').hitTestable(),
      'The confirmed recipe must advance to a payable tender.',
    );
    expect(
      await tester.runAsync(() => temp.exists()),
      true,
      reason: 'Owned split fixture disappeared during pre-tender persistence',
    );
    expect(
      find.text('Confirm'),
      findsOneWidget,
      reason:
          'Cash collection must open only after durable unpaid journal creation. Visible text: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).whereType<String>().join(" | ")}',
    );
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
    container.dispose();
    disposed = true;
    await drain(tester);
  }

  Future<void> splitOne(
    WidgetTester tester, {
    Future<void> Function()? afterSplitTap,
  }) async {
    final split = find.widgetWithIcon(FilledButton, Icons.call_split);
    await waitForControl(tester, split, 'The table must offer Split bill.');
    await tester.ensureVisible(split);
    await tester.pump();
    await waitForControl(
      tester,
      split.hitTestable(),
      'The table loading overlay must finish before splitting.',
    );
    expect(tester.widget<FilledButton>(split).onPressed, isNotNull);
    await tester.tap(split.hitTestable());
    if (afterSplitTap != null) await afterSplitTap();
    // _splitBill awaits real table persistence and the serialized flush before
    // presenting this dialog. A fixed host delay does not establish readiness.
    final add = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithIcon(IconButton, Icons.add),
    );
    await waitForControl(
      tester,
      add.hitTestable(),
      'The durable table flush must open the split dialog.',
    );
    expect(tester.widget<IconButton>(add).onPressed, isNotNull);
    await tester.tap(add.hitTestable());
    await tester.pump();
    final pay = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Pay this part'),
    );
    await waitForControl(
      tester,
      pay.hitTestable(),
      'The selected part must be payable.',
    );
    expect(tester.widget<FilledButton>(pay).onPressed, isNotNull);
    await tester.tap(pay.hitTestable());
    bool splitApplied() {
      final cart = container.read(cartProvider);
      final rest = container.read(tableSplitRestProvider);
      return cart.length == 1 &&
          cart.single.qty == 1 &&
          rest?.length == 1 &&
          rest!.single.qty == 1 &&
          find.byType(AlertDialog).evaluate().isEmpty;
    }

    for (var i = 0; i < 80 && !splitApplied(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      splitApplied(),
      isTrue,
      reason:
          'The split dialog must close after applying exactly one item to each side.',
    );
    expect(container.read(cartProvider).single.qty, 1);
    expect(container.read(tableSplitRestProvider)!.single.qty, 1);
    expect(tester.takeException(), isNull, reason: 'after split');
  }

  testWidgets(
    'split dialog waits for real serialized table flush before selection',
    (tester) async {
      await mount(tester);
      await waitForControl(
        tester,
        find.widgetWithIcon(FilledButton, Icons.call_split).hitTestable(),
        'The table must be loaded before installing the flush gate.',
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      final held = TableTabService().exclusive(tableName, () async {
        entered.complete();
        await release.future;
      });
      await tester.runAsync(() => entered.future);
      try {
        await splitOne(
          tester,
          afterSplitTap: () async {
            await tester.pump();
            expect(release.isCompleted, isFalse);
            expect(
              find.byType(AlertDialog),
              findsNothing,
              reason:
                  'The actual serialized table save cannot finish while its predecessor is held.',
            );
            expect(container.read(cartProvider).single.qty, 2);
            expect(container.read(tableSplitRestProvider), isNull);
            release.complete();
            await tester.runAsync(() => held);
          },
        );
        final saved =
            (await tester.runAsync(
              () => AppDatabase.instance.db.query(
                'table_tabs',
                where: 'table_name=?',
                whereArgs: [tableName],
              ),
            ))!;
        expect(
          (jsonDecode(saved.single['items'] as String) as List).single['qty'],
          2,
        );
        expect(adapter.prepares, 0);
        expect(adapter.resumes, 0);
        expect(adapter.journal, isNull);
        expect(
          await tester.runAsync(() => AppDatabase.instance.db.query('orders')),
          isEmpty,
        );
      } finally {
        if (!release.isCompleted) release.complete();
        await tester.runAsync(() => held);
        await unmount(tester);
      }
    },
  );

  testWidgets(
    'actual cashier mixed recipe and default finished with global stock ON',
    (tester) async {
      final original = container.read(cartProvider);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          ingredientCashierEnabledProvider.overrideWithValue(true),
          shiftFeatureEnabledProvider.overrideWith((ref) async => false),
        ],
      );
      container.read(currentUserProvider.notifier).state = _cashier;
      late String flour;
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        await db.update('shop_profile', {'track_stock': 1}, where: 'id=1');
        final id = await db.insert('products', {
          'name': 'QA bottle',
          'sku': 'bottle',
          'barcode': '',
          'sell_price': 2,
          'stock_qty': 5,
        });
        final bottle = ProductEntity.fromMap(
          (await db.query('products', where: 'id=?', whereArgs: [id])).single,
        );
        final ingredients = RestaurantIngredientService(db);
        flour = await ingredients.createIngredient(
          'Flour',
          IngredientMeasure.mass,
        );
        await ingredients.recordMovement(
          ingredientId: flour,
          delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
          reason: IngredientMovementReason.opening,
          sourceReference: 'mixed fake opening',
          idempotencyKey: 'mixed-opening',
        );
        final version = await ingredients.createRecipeVersion(99, [
          IngredientRecipeLine(
            ingredientId: flour,
            quantity: IngredientQuantity.parse('50', IngredientUnit.gram),
          ),
        ]);
        await ProductStockConfig(db).save(
          actorId: _cashier.id,
          productId: 99,
          selection: OrderStockSelection(
            OrderStockSource.recipe,
            recipeVersionId: version,
          ),
        );
        final cart = [
          ...original,
          CartItem(product: bottle, qty: 1, unitPrice: 2),
        ];
        container.read(cartProvider.notifier).replaceAll(cart);
        await TableTabService().save(tableName, cart);
      });
      await mount(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      // Wait for real SQLite completion, not a fixed host-speed assumption.
      for (
        var i = 0;
        i < 80 && find.text('Review recorded receipt').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Review recorded receipt'), findsOneWidget);
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        expect(await db.query('orders'), hasLength(1));
        expect(
          (await db.query('products', where: 'id=99')).single['stock_qty'],
          5,
        );
        expect(
          (await db.query(
            'products',
            where: "sku='bottle'",
          )).single['stock_qty'],
          4,
        );
        expect(
          await RestaurantIngredientService(db).balanceMicroUnits(flour),
          900000000,
        );
        expect(
          (await db.query(
            'order_stock_lines_v1',
          )).map((r) => r['source']).toSet(),
          {'recipe', 'finished'},
        );
      });
      await unmount(tester);
    },
  );

  testWidgets(
    'real local split checkout atomically records sale tender ingredients and remainder',
    (tester) async {
      final reviewReceipt = find.byWidgetPredicate(
        (widget) =>
            widget is FilledButton &&
            widget.onPressed != null &&
            widget.child is Text &&
            (widget.child! as Text).data == 'Review recorded receipt',
        description: 'enabled recorded-receipt review action',
      );
      final originalCart = container.read(cartProvider);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          ingredientCashierEnabledProvider.overrideWithValue(true),
          shiftFeatureEnabledProvider.overrideWith((ref) async => false),
        ],
      );
      container.read(currentUserProvider.notifier).state = _cashier;
      container.read(cartProvider.notifier).replaceAll(originalCart);
      late RestaurantIngredientService ingredients;
      late String flour;
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        await db.update('table_tabs', {
          'sent': jsonEncode({'99': 2}),
        }, where: "table_name='$tableName'");
        ingredients = RestaurantIngredientService(db);
        flour = await ingredients.createIngredient(
          'Flour',
          IngredientMeasure.mass,
        );
        await ingredients.recordMovement(
          ingredientId: flour,
          delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
          reason: IngredientMovementReason.opening,
          sourceReference: 'fake fixture',
          idempotencyKey: 'opening',
        );
        final selectedRecipe = await ingredients.createRecipeVersion(99, [
          IngredientRecipeLine(
            ingredientId: flour,
            quantity: IngredientQuantity.parse('50', IngredientUnit.gram),
          ),
        ]);
        await ProductStockConfig(AppDatabase.instance.db).save(
          actorId: _cashier.id,
          productId: 99,
          selection: OrderStockSelection(
            OrderStockSource.recipe,
            recipeVersionId: selectedRecipe,
          ),
        );
      });
      await mount(tester);
      await splitOne(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        final sales = await db.query('orders');
        expect(sales, hasLength(1));
        expect(sales.single['total_amount'], 4);
        expect((await db.query('order_items')).single['qty'], 1);
        expect(await db.query('order_tenders'), isNotEmpty);
        expect(
          (jsonDecode(
                    (await db.query(
                          'table_tabs',
                          where: "table_name='$tableName'",
                        )).single['items']
                        as String,
                  )
                  as List)
              .single['qty'],
          1,
        );
        expect(
          (await db.query('products', where: 'id=99')).single['stock_qty'],
          5,
        );
        expect(await ingredients.balanceMicroUnits(flour), 950000000);
        expect(
          jsonDecode(
            (await db.query(
                  'table_tabs',
                  where: "table_name='$tableName'",
                )).single['sent']
                as String,
          ),
          {'99': 1.0},
        );
      });
      expect(container.read(cartProvider).single.qty, 1);
      expect(container.read(tableSplitRestProvider), isNull);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      await waitForControl(
        tester,
        reviewReceipt,
        'The recorded journal must finish recovery and enable receipt review.',
      );
      await tester.tap(reviewReceipt);
      await drain(tester);
      await tester.pump(const Duration(seconds: 6));
      await drain(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        final sales = await db.query('orders');
        expect(sales, hasLength(2));
        expect(
          sales.fold<num>(0, (sum, row) => sum + (row['total_amount'] as num)),
          8,
        );
        expect(await ingredients.balanceMicroUnits(flour), 900000000);
        expect(await db.query('restaurant_sale_requests_v1'), hasLength(2));
        expect(await db.query('order_tenders'), hasLength(2));
        expect(await db.query('ingredient_sale_consumption_v1'), hasLength(2));
        expect(
          await IngredientCheckoutAttemptStore(db).pending('local-register'),
          isNull,
        );
        expect(
          await db.query('table_tabs', where: "table_name='$tableName'"),
          isEmpty,
        );
        expect(
          (await db.query('products', where: 'id=99')).single['stock_qty'],
          5,
        );
      });
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      await waitForControl(
        tester,
        reviewReceipt,
        'The recorded journal must finish recovery and enable receipt review.',
      );
      await tester.tap(reviewReceipt);
      await drain(tester);
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        final journals = await db.query(IngredientPaymentJournal.table);
        expect(journals, hasLength(2));
        expect(
          journals.every((row) => row['terminal_kind'] == 'reviewed'),
          true,
        );
        expect(
          await db.query(
            IngredientPaymentJournal.events,
            where: "kind='receipt_reviewed'",
          ),
          hasLength(2),
        );
        expect(await db.query('orders'), hasLength(2));
      });
      expect(container.read(cartProvider), isEmpty);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
  testWidgets(
    'canceled split payment journal survives database and provider restart',
    (tester) async {
      final cart = container.read(cartProvider);
      container.dispose();
      ProviderContainer realContainer() => ProviderContainer(
        overrides: [
          ingredientCashierEnabledProvider.overrideWithValue(true),
          shiftFeatureEnabledProvider.overrideWith((ref) async => false),
        ],
      );
      container = realContainer();
      container.read(currentUserProvider.notifier).state = _cashier;
      container.read(cartProvider.notifier).replaceAll(cart);
      late String flour;
      await tester.runAsync(() async {
        final ingredients = RestaurantIngredientService(
          AppDatabase.instance.db,
        );
        flour = await ingredients.createIngredient(
          'Flour',
          IngredientMeasure.mass,
        );
        await ingredients.recordMovement(
          ingredientId: flour,
          delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
          reason: IngredientMovementReason.opening,
          sourceReference: 'fake restart fixture',
          idempotencyKey: 'opening',
        );
        final selectedRecipe = await ingredients.createRecipeVersion(99, [
          IngredientRecipeLine(
            ingredientId: flour,
            quantity: IngredientQuantity.parse('50', IngredientUnit.gram),
          ),
        ]);
        await ProductStockConfig(AppDatabase.instance.db).save(
          actorId: _cashier.id,
          productId: 99,
          selection: OrderStockSelection(
            OrderStockSource.recipe,
            recipeVersionId: selectedRecipe,
          ),
        );
      });
      await mount(tester);
      await splitOne(tester);
      await chooseRecipe(tester);
      await tester.tap(
        find
            .descendant(
              of: find.ancestor(
                of: find.text('Confirm'),
                matching: find.byType(AlertDialog),
              ),
              matching: find.text('Cancel'),
            )
            .hitTestable(),
      );
      await drain(tester);
      late String originalKey;
      await tester.runAsync(() async {
        final journal =
            (await AppDatabase.instance.db.query(
              IngredientPaymentJournal.table,
            )).single;
        originalKey = journal['request_key'] as String;
        expect(journal['final_payload'], isNull);
        expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      });
      await tester.pumpWidget(const SizedBox());
      await drain(tester);
      container.dispose();
      await tester.runAsync(() async {
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
      });
      container = realContainer();
      container.read(currentUserProvider.notifier).state = _cashier;
      await mount(tester);
      expect(
        find.textContaining('Cash outcome is unknown. Do not collect again.'),
        findsOneWidget,
      );
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      await tester.runAsync(() async {
        final db = AppDatabase.instance.db;
        final journal = (await db.query(IngredientPaymentJournal.table)).single;
        expect(journal['request_key'], originalKey);
        expect(journal['terminal_kind'], isNull);
        expect(await db.query('orders'), isEmpty);
        expect(
          await RestaurantIngredientService(db).balanceMicroUnits(flour),
          1000000000,
        );
        final saved =
            (await db.query(
              'table_tabs',
              where: "table_name='$tableName'",
            )).single;
        expect((jsonDecode(saved['items'] as String) as List).single['qty'], 2);
      });
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
  testWidgets(
    'default off table split stays visible without ingredient adapter',
    (tester) async {
      final originalCart = container.read(cartProvider);
      container.dispose();
      container = ProviderContainer(
        overrides: [
          ingredientCashierEnabledProvider.overrideWithValue(false),
          ingredientCashierAdapterProvider.overrideWithValue(adapter),
          shiftFeatureEnabledProvider.overrideWith((ref) async => false),
        ],
      );
      container.read(currentUserProvider.notifier).state = _cashier;
      container.read(cartProvider.notifier).replaceAll(originalCart);
      await mount(tester);
      await splitOne(tester);
      await tester.ensureVisible(
        find.widgetWithIcon(FilledButton, Icons.payment),
      );
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithIcon(FilledButton, Icons.payment),
            )
            .onPressed,
        isNotNull,
      );
      expect(adapter.prepares, 0);
      expect(adapter.resumes, 0);
      expect(find.byType(IngredientRecipeSelectionDialog), findsNothing);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
  for (final disposeScope in [false, true]) {
    testWidgets('late checkout releases only a live scope: $disposeScope', (
      tester,
    ) async {
      adapter.resumeGate = Completer<OrderEntity>();
      adapter.recipeGate = Completer<void>();
      await mount(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      expect(adapter.resumes, 1);
      final lease = container.read(tableCheckoutBusyProvider.notifier);
      expect(lease.state, true);
      await tester.pumpWidget(const SizedBox());
      await drain(tester);
      if (disposeScope) {
        container.dispose();
        disposed = true;
      }
      adapter.resumeGate!.complete(_receipt);
      await drain(tester);
      expect(tester.takeException(), isNull);
      if (!disposeScope) expect(lease.state, false);
      expect(adapter.resumes, 1);
      if (!disposeScope) await unmount(tester);
    });
  }
  testWidgets('full table checkout freezes whole bill and empty remainder', (
    tester,
  ) async {
    await mount(tester);
    await chooseRecipe(tester);
    await tester.tap(find.text('Confirm'));
    await drain(tester);
    expect(adapter.prepares, 1);
    expect(adapter.resumes, 1);
    expect(adapter.frozen!.tableNumber, tableName);
    expect(adapter.frozen!.items.single.qty, 2);
    expect(adapter.frozen!.expectedTableItems!.single.qty, 2);
    expect(adapter.frozen!.tableRemainingItems, isEmpty);
    expect(adapter.frozen!.paidAmount, 8);
    expect(container.read(cartProvider), isEmpty);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets('partial table UI preserves exact whole and unpaid remainder', (
    tester,
  ) async {
    await mount(tester);
    await splitOne(tester);
    await chooseRecipe(tester);
    await tester.tap(find.text('Confirm'));
    await drain(tester);
    expect(adapter.prepares, 1);
    expect(adapter.resumes, 1);
    expect(adapter.frozen!.items.single.qty, 1);
    expect(adapter.frozen!.expectedTableItems!.single.qty, 2);
    expect(adapter.frozen!.tableRemainingItems!.single.qty, 1);
    expect(adapter.frozen!.paidAmount, 4);
    expect(container.read(cartProvider).single.qty, 1);
    expect(container.read(tableSplitRestProvider), isNull);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets('partial tender cancel preserves split and full stored bill', (
    tester,
  ) async {
    await mount(tester);
    await splitOne(tester);
    await chooseRecipe(tester);
    await tester.tap(
      find
          .descendant(
            of: find.ancestor(
              of: find.text('Confirm'),
              matching: find.byType(AlertDialog),
            ),
            matching: find.text('Cancel'),
          )
          .hitTestable(),
    );
    await drain(tester);
    expect(adapter.prepares, 0);
    expect(adapter.resumes, 0);
    expect(adapter.journal, isNotNull);
    expect(adapter.journal!.finalPayload, isNull);
    expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
    expect(container.read(cartProvider).single.qty, 1);
    expect(container.read(tableSplitRestProvider)!.single.qty, 1);
    final saved =
        (await tester.runAsync(
          () => AppDatabase.instance.db.query(
            'table_tabs',
            where: "table_name='$tableName'",
          ),
        ))!;
    expect(
      (jsonDecode(saved.single['items'] as String) as List).single['qty'],
      2,
    );
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets(
    'partial prepare failure preserves split and blocks another tender',
    (tester) async {
      adapter.failPrepare = true;
      await mount(tester);
      await splitOne(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      expect(adapter.prepares, 1);
      expect(adapter.resumes, 0);
      expect(container.read(cartProvider).single.qty, 1);
      expect(container.read(tableSplitRestProvider)!.single.qty, 1);
      await tester.tap(find.text('Check recovery state'));
      await drain(tester);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(adapter.prepares, 1);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
}
