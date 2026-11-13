import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_ui.dart';

const user = UserSession(
  id: 1,
  username: 'cashier',
  displayName: 'Cashier',
  role: 'cashier',
);
const product = ProductEntity(
  id: 1,
  name: 'خبز',
  sku: 'bread',
  barcode: '',
  costPrice: 1,
  sellPrice: 2,
  stockQty: 20,
  lowStockThreshold: 0,
  currencyCode: 'USD',
);
const receipt = OrderEntity(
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

class FakeAdapter implements IngredientCheckoutUiAdapter {
  @override
  bool enabled = true;
  int recipeCalls = 0, resumes = 0;
  bool fail = false, failRecipes = false;
  Completer<void>? wait;
  final resumedKeys = <String>[];
  IngredientCheckoutRecovery? recovery = const IngredientCheckoutRecovery(
    requestKey: 'original',
    userId: 1,
    amount: '4.00',
    currencyCode: 'USD',
    itemsSummary: 'خبز × 2',
    tableNumber: 'طاولة ١',
  );
  @override
  Future<List<IngredientRecipeChoice>> recipes(Set<int> ids) async {
    recipeCalls++;
    if (failRecipes) throw StateError('fake load');
    return [
      for (final id in ids)
        IngredientRecipeChoice(
          productId: id,
          recipeId: 'recipe-$id',
          version: 2,
          summary: 'طحين 25 g / وحدة واحدة',
        ),
    ];
  }

  @override
  Future<IngredientCheckoutRecovery?> pending() async => recovery;
  int abandoned = 0;
  @override
  Future<void> abandon({
    required String expectedRequestKey,
    required String reason,
  }) async {
    if (recovery?.requestKey != expectedRequestKey || reason.isEmpty) {
      throw StateError('Invalid abandonment');
    }
    abandoned++;
    recovery = null;
  }

  @override
  Future<OrderEntity> resume({required String expectedRequestKey}) async {
    if (recovery?.requestKey != expectedRequestKey) {
      throw StateError('Stale request');
    }
    resumes++;
    resumedKeys.add(recovery!.requestKey);
    await wait?.future;
    if (fail) throw StateError('offline');
    recovery = null;
    return receipt;
  }
}

void main() {
  Future<ProviderContainer> show(
    WidgetTester t,
    FakeAdapter adapter,
    Widget child, {
    bool ar = false,
    UserSession? actor = user,
  }) async {
    final c = ProviderContainer(
      overrides: [
        ingredientCheckoutUiAdapterProvider.overrideWithValue(adapter),
      ],
    );
    c.read(currentUserProvider.notifier).state = actor;
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          locale: Locale(ar ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  testWidgets('terminal review cancels safely and requires explicit reason', (
    t,
  ) async {
    final a = FakeAdapter();
    await show(t, a, const IngredientCheckoutRecoveryPanel());
    await t.tap(find.text('Review uncommitted request'));
    await t.pumpAndSettle();
    await t.tap(find.text('Keep pending'));
    await t.pumpAndSettle();
    expect(a.abandoned, 0);
    expect(a.recovery, isNotNull);
    await t.tap(find.text('Review uncommitted request'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Cashier cancelled before sale');
    await t.tap(find.text('Release request'));
    await t.pumpAndSettle();
    expect(a.abandoned, 1);
    expect(a.recovery, isNull);
    expect(find.text('No pending checkout'), findsOneWidget);
  });

  testWidgets(
    'default disabled does not invoke adapter or expose recipe choice',
    (t) async {
      final a = FakeAdapter()..enabled = false;
      await show(
        t,
        a,
        const IngredientRecipeSelectionDialog(products: [product]),
      );
      expect(a.recipeCalls, 0);
      expect(find.textContaining('Unavailable'), findsOneWidget);
    },
  );
  testWidgets(
    'every product must be chosen, cancel has no selection, submit once',
    (t) async {
      final a = FakeAdapter();
      Map<int, String>? result;
      int completions = 0;
      final opener = Builder(
        builder:
            (context) => TextButton(
              onPressed: () async {
                result = await showDialog<Map<int, String>>(
                  context: context,
                  builder:
                      (_) => IngredientRecipeSelectionDialog(
                        products: [
                          product,
                          ProductEntity.fromMap({
                            ...product.toMap(),
                            'id': 2,
                            'name': 'Second',
                          }),
                        ],
                      ),
                );
                completions++;
              },
              child: const Text('Open'),
            ),
      );
      await show(t, a, opener);
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Use selected versions'),
            )
            .onPressed,
        isNull,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(result, isNull);
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('طحين').first);
      await t.pump();
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Use selected versions'),
            )
            .onPressed,
        isNull,
      );
      await t.tap(find.textContaining('طحين').last);
      await t.pump();
      await t.tap(find.text('Use selected versions'));
      await t.pumpAndSettle();
      expect(result, {1: 'recipe-1', 2: 'recipe-2'});
      expect(completions, 2);
      expect(a.resumes, 0);
    },
  );
  testWidgets(
    'recovery failure retains original retry and repeated taps single flight',
    (t) async {
      final a = FakeAdapter()..fail = true;
      await show(t, a, const IngredientCheckoutRecoveryPanel());
      a.wait = Completer<void>();
      await t.tap(find.text('Retry / reconcile original checkout'));
      await t.pump();
      await t.tap(find.text('Retry / reconcile original checkout'));
      expect(a.resumes, 1);
      a.wait!.complete();
      await t.pumpAndSettle();
      expect(find.textContaining('Original request retained'), findsOneWidget);
      expect(find.text('4.00 USD'), findsOneWidget);
      a.wait = null;
      a.fail = false;
      await t.tap(find.text('Retry / reconcile original checkout'));
      await t.pumpAndSettle();
      expect(a.resumedKeys, ['original', 'original']);
      expect(find.text('No pending checkout'), findsOneWidget);
    },
  );
  testWidgets('different actor cannot see frozen details or resume', (t) async {
    final a = FakeAdapter();
    final c = await show(t, a, const IngredientCheckoutRecoveryPanel());
    c.read(currentUserProvider.notifier).state = const UserSession(
      id: 2,
      username: 'other',
      displayName: 'Other',
      role: 'cashier',
    );
    await t.pumpAndSettle();
    expect(find.text('4.00 USD'), findsNothing);
    expect(find.text('Retry / reconcile original checkout'), findsNothing);
    expect(a.resumes, 0);
  });
  testWidgets(
    'actor switch while recipe dialog open disables selection submit',
    (t) async {
      final a = FakeAdapter();
      final c = await show(
        t,
        a,
        const IngredientRecipeSelectionDialog(products: [product]),
      );
      await t.tap(find.textContaining('طحين'));
      await t.pump();
      c.read(currentUserProvider.notifier).state = null;
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Use selected versions'),
            )
            .onPressed,
        isNull,
      );
    },
  );
  testWidgets(
    'Arabic narrow two-times selection and recovery have no overflow',
    (t) async {
      await t.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final a = FakeAdapter();
      await show(
        t,
        a,
        const IngredientRecipeSelectionDialog(products: [product]),
        ar: true,
      );
      expect(t.takeException(), isNull);
      expect(find.text('اختيار الوصفات المحددة'), findsOneWidget);
      await show(t, a, const IngredientCheckoutRecoveryPanel(), ar: true);
      expect(t.takeException(), isNull);
      expect(find.text('استعادة الدفع المعلّق'), findsOneWidget);
    },
  );
  testWidgets('recipe load failure can retry into selectable choices', (
    t,
  ) async {
    final a = FakeAdapter()..failRecipes = true;
    await show(
      t,
      a,
      const IngredientRecipeSelectionDialog(products: [product]),
    );
    expect(find.text('Retry loading'), findsOneWidget);
    a.failRecipes = false;
    await t.tap(find.text('Retry loading'));
    await t.pumpAndSettle();
    expect(find.text('Retry loading'), findsNothing);
    expect(find.textContaining('طحين'), findsOneWidget);
  });
  testWidgets('stale recovery panel cannot execute a replacement request', (
    t,
  ) async {
    final a = FakeAdapter();
    await show(t, a, const IngredientCheckoutRecoveryPanel());
    a.recovery = const IngredientCheckoutRecovery(
      requestKey: 'new-request',
      userId: 1,
      amount: '9.00',
      currencyCode: 'USD',
      itemsSummary: 'different bill',
    );
    await t.tap(find.text('Retry / reconcile original checkout'));
    await t.pumpAndSettle();
    expect(a.resumes, 0);
    expect(a.recovery!.requestKey, 'new-request');
    expect(find.textContaining('Original request retained'), findsOneWidget);
  });
}
