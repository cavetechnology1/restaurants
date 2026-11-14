import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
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
);

class _TenderAdapter extends LocalIngredientCheckoutAdapter {
  _TenderAdapter(UserSession? Function() actor) : super(currentUser: actor);
  @override
  bool get enabled => true;
  int prepares = 0, resumes = 0, begins = 0, reviews = 0;
  bool failBegin = false;
  IngredientPaymentJournalEntry? journal;
  IngredientCheckoutPayload? unpaid;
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
  Future<List<IngredientRecipeChoice>> recipes(Set<int> ids) async => [
    const IngredientRecipeChoice(
      productId: 99,
      recipeId: 'recipe-v1',
      version: 1,
      summary: 'Flour 50 g per unit',
    ),
  ];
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
    committed = true;
    return _receipt;
  }
}

void main() {
  late Directory temp;
  late ProviderContainer container;
  late _TenderAdapter adapter;
  bool disposed = false;
  bool widgetCleanupRegistered = false;
  setUp(() async {
    disposed = false;
    widgetCleanupRegistered = false;
    temp = await Directory.systemTemp.createTemp('restaurants_tender_fake_');
    PathProviderPlatform.instance = _Paths(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await AppDatabase.instance.db.update('shop_profile', {
      'track_stock': 0,
    }, where: 'id=1');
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
      const CartItem(product: product, qty: 1, unitPrice: 4),
    ]);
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

  Future<void> mount(WidgetTester tester, {Key? key}) async {
    if (!widgetCleanupRegistered) {
      widgetCleanupRegistered = true;
      addTearDown(() async {
        // Even assertion failures must finish widget disposal before providers,
        // SQLite and the owned fixture directory are torn down.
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
            body: WorkspaceScope(navigate: (_) {}, child: PosScreen(key: key)),
          ),
        ),
      ),
    );
    await drain(tester);
  }

  Future<void> chooseRecipe(WidgetTester tester) async {
    await tester.ensureVisible(
      find.widgetWithIcon(FilledButton, Icons.payment),
    );
    await tester.tap(find.widgetWithIcon(FilledButton, Icons.payment));
    await drain(tester);
    expect(find.byType(IngredientRecipeSelectionDialog), findsOneWidget);
    await tester.tap(find.textContaining('Flour 50 g'));
    await tester.pump();
    await tester.tap(find.text('Use selected versions'));
    await drain(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
    container.dispose();
    disposed = true;
    await drain(tester);
  }

  testWidgets('fresh cash checkout freezes recipe and tender once', (
    tester,
  ) async {
    await mount(tester);
    await chooseRecipe(tester);
    await tester.tap(find.text('Confirm'));
    await drain(tester);
    expect(adapter.prepares, 1);
    expect(adapter.resumes, 1);
    expect(adapter.frozen!.effectiveRecipes, {99: 'recipe-v1'});
    expect(adapter.frozen!.items.single.product.name, 'Frozen bread');
    expect(adapter.frozen!.items.single.product.costPrice, 1);
    expect(adapter.frozen!.paidAmount, 4);
    expect(adapter.journal, isNotNull);
    expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
    expect(adapter.reviews, 0);
    expect(container.read(cartProvider).single.qty, 1);
    await tester.tap(find.text('Review recorded receipt'));
    await drain(tester);
    await tester.tap(find.text('Clear current cart'));
    await drain(tester);
    expect(adapter.reviews, 1);
    expect(adapter.journal, isNull);
    expect(container.read(cartProvider), isEmpty);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets('failed pre-tender persistence never opens cash collection', (
    tester,
  ) async {
    adapter.failBegin = true;
    await mount(tester);
    await chooseRecipe(tester);
    expect(adapter.begins, 1);
    expect(adapter.journal, isNull);
    expect(adapter.prepares, 0);
    expect(adapter.resumes, 0);
    expect(find.text('Confirm'), findsNothing);
    expect(container.read(cartProvider).single.qty, 1);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets('cancel recipe selection never opens tender or prepares', (
    tester,
  ) async {
    await mount(tester);
    await tester.ensureVisible(
      find.widgetWithIcon(FilledButton, Icons.payment),
    );
    await tester.tap(find.widgetWithIcon(FilledButton, Icons.payment));
    await drain(tester);
    await tester.tap(find.text('Cancel'));
    await drain(tester);
    expect(find.text('Confirm'), findsNothing);
    expect(adapter.prepares, 0);
    expect(adapter.resumes, 0);
    expect(adapter.begins, 0);
    expect(adapter.journal, isNull);
    expect(container.read(cartProvider).single.qty, 1);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets(
    'cancel cash tender preserves unpaid journal without inferring cash disposition',
    (tester) async {
      await mount(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Cancel'));
      await drain(tester);
      expect(adapter.prepares, 0);
      expect(adapter.resumes, 0);
      expect(adapter.begins, 1);
      expect(adapter.journal, isNotNull);
      expect(adapter.journal!.finalPayload, isNull);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(container.read(cartProvider).single.qty, 1);
      await mount(tester, key: const ValueKey('cancel-reopened'));
      expect(adapter.journal, isNotNull);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
  testWidgets(
    'explicit no-cash review clears only canceled journal and preserves cart',
    (tester) async {
      await mount(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Cancel'));
      await drain(tester);
      await tester.tap(find.text('Declare no cash collected'));
      await drain(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Reason'),
        'Verified no cash was handed over',
      );
      await tester.tap(find.text('Confirm no cash collected'));
      await drain(tester);
      expect(adapter.journal, isNull);
      expect(adapter.prepares, 0);
      expect(adapter.resumes, 0);
      expect(container.read(cartProvider).single.qty, 1);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
  testWidgets(
    'unknown cash recovery records verified prior receipt without another collection',
    (tester) async {
      await mount(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Cancel'));
      await drain(tester);
      await tester.tap(find.text('Record cash already received'));
      await drain(tester);
      expect(find.text('Confirm'), findsNothing);
      await tester.enterText(
        find.widgetWithText(TextField, 'Cash already received'),
        '4',
      );
      await tester.tap(find.text('Record verified cash'));
      await drain(tester);
      expect(adapter.begins, 1);
      expect(adapter.prepares, 1);
      expect(adapter.resumes, 0);
      expect(adapter.journal!.finalPayload, isNotNull);
      await tester.tap(find.text('Retry recorded checkout'));
      await drain(tester);
      expect(adapter.resumes, 1);
      expect(adapter.begins, 1);
      expect(find.text('Confirm'), findsNothing);
      expect(find.text('Review recorded receipt'), findsOneWidget);
      expect(adapter.reviews, 0);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
  testWidgets(
    'prepare failure after cash locks review and cannot collect again',
    (tester) async {
      adapter.failPrepare = true;
      await mount(tester);
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      expect(adapter.prepares, 1);
      expect(adapter.resumes, 0);
      expect(container.read(cartProvider).single.qty, 1);
      expect(
        find.textContaining('Payment outcome needs manual review'),
        findsOneWidget,
      );
      await tester.tap(find.text('Check recovery state'));
      await drain(tester);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(adapter.prepares, 1);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );

  testWidgets(
    'uncertain cash remains blocked through route and actor changes',
    (tester) async {
      adapter.failPrepare = true;
      await mount(tester, key: const ValueKey('before-failure'));
      await chooseRecipe(tester);
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      expect(adapter.prepares, 1);
      expect(container.read(ingredientCashierUncertainProvider), true);
      await mount(tester, key: const ValueKey('after-failure'));
      expect(
        find.textContaining('Cash outcome is unknown. Do not collect again.'),
        findsOneWidget,
      );
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(find.text('Review recovered checkout'), findsNothing);
      container.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'other',
        displayName: 'Other',
        role: 'cashier',
      );
      await drain(tester);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      container.read(currentUserProvider.notifier).state = _cashier;
      await drain(tester);
      await tester.tap(find.text('Check recovery state'));
      await drain(tester);
      expect(container.read(ingredientCashierUncertainProvider), true);
      expect(container.read(cartProvider).single.qty, 1);
      expect(adapter.prepares, 1);
      expect(adapter.resumes, 0);
      expect(find.text('Review uncommitted request'), findsNothing);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );

  testWidgets(
    'actor switch during confirmed cash preserves uncertainty before prepare guard',
    (tester) async {
      await mount(tester);
      await chooseRecipe(tester);
      container.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'other',
        displayName: 'Other',
        role: 'cashier',
      );
      await tester.pump();
      await tester.tap(find.text('Confirm'));
      await drain(tester);
      expect(adapter.prepares, 0);
      expect(adapter.resumes, 0);
      expect(container.read(ingredientCashierUncertainProvider), true);
      container.read(currentUserProvider.notifier).state = _cashier;
      await drain(tester);
      expect(find.widgetWithIcon(FilledButton, Icons.payment), findsNothing);
      expect(container.read(cartProvider).single.qty, 1);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    },
  );
}
