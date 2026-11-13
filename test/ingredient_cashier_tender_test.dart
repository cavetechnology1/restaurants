import 'dart:io';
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
  int prepares = 0, resumes = 0;
  bool failPrepare = false;
  IngredientCheckoutPayload? frozen;
  @override
  Future<IngredientCheckoutRecovery?> pending() async => null;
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
    return _receipt;
  }
}

void main() {
  late Directory temp;
  late ProviderContainer container;
  late _TenderAdapter adapter;
  bool disposed = false;
  setUp(() async {
    disposed = false;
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
    expect(adapter.frozen!.ingredientRecipeVersions, {99: 'recipe-v1'});
    expect(adapter.frozen!.items.single.product.name, 'Frozen bread');
    expect(adapter.frozen!.items.single.product.costPrice, 1);
    expect(adapter.frozen!.paidAmount, 4);
    expect(container.read(cartProvider), isEmpty);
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
    expect(container.read(cartProvider).single.qty, 1);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
  testWidgets('cancel cash tender leaves cart and creates no attempt', (
    tester,
  ) async {
    await mount(tester);
    await chooseRecipe(tester);
    await tester.tap(find.text('Cancel'));
    await drain(tester);
    expect(adapter.prepares, 0);
    expect(adapter.resumes, 0);
    expect(container.read(cartProvider).single.qty, 1);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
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
        find.textContaining('Payment outcome needs manual review'),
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
