import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'package:cave_restaurants/features/restaurant/product_stock_config_screen.dart';

class FakeConfig implements ProductStockConfig {
  final saved = <OrderStockSelection>[];
  String? storedSource;
  Completer<void>? pending;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  Future<List<Map<String, Object?>>> list(int actorId) async => [
    {
      'id': 1,
      'name': 'Meal',
      'source': storedSource,
      'recipe_version_id': null,
    },
  ];
  @override
  Future<List<Map<String, Object?>>> listRecipes(int actorId) async => [
    {'id': 'recipe-1', 'product_id': 1, 'version': 1},
  ];
  @override
  Future<void> save({
    required int actorId,
    required int productId,
    required OrderStockSelection selection,
  }) async {
    saved.add(selection);
    await pending?.future;
  }
}

const manager = UserSession(
  id: 1,
  username: 'manager',
  displayName: 'Manager',
  role: 'manager',
);
void main() {
  Future<ProviderContainer> show(
    WidgetTester t,
    FakeConfig service, {
    bool ar = false,
  }) async {
    final c = ProviderContainer(
      overrides: [productStockConfigProvider.overrideWithValue(service)],
    );
    c.read(currentUserProvider.notifier).state = manager;
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          locale: ar ? const Locale('ar') : const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(ar ? 2 : 1)),
            child: const Scaffold(body: ProductStockConfigScreen()),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  Future<void> pick(WidgetTester t, String text, Type type) async {
    final f = find.byWidgetPredicate((w) => w.runtimeType == type);
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
    await t.tap(find.text(text).last);
    await t.pumpAndSettle();
  }

  testWidgets(
    'explicit source required, saving is single-flight; recipe requires version',
    (t) async {
      final f = FakeConfig();
      await show(t, f);
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save source'),
            )
            .onPressed,
        isNull,
      );
      await pick(t, 'Meal', DropdownButtonFormField<int>);
      await pick(
        t,
        'Recipe ingredients',
        DropdownButtonFormField<OrderStockSource>,
      );
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save source'),
            )
            .onPressed,
        isNull,
      );
      await pick(t, 'Version 1', DropdownButtonFormField<String>);
      f.pending = Completer<void>();
      final save = find.text('Save source');
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pump();
      await t.tap(save);
      await t.pump();
      expect(f.saved, hasLength(1));
      expect(f.saved.single.recipeVersionId, 'recipe-1');
      f.pending!.complete();
      await t.pumpAndSettle();
      expect(find.textContaining('Saved.'), findsOneWidget);
    },
  );
  testWidgets(
    'session replacement removes unsaved draft and unauthorized view',
    (t) async {
      final f = FakeConfig();
      final c = await show(t, f);
      await pick(t, 'Meal', DropdownButtonFormField<int>);
      await pick(
        t,
        'Finished product stock',
        DropdownButtonFormField<OrderStockSource>,
      );
      c.read(currentUserProvider.notifier).state = const UserSession(
        id: 1,
        username: 'manager',
        displayName: 'New session',
        role: 'manager',
      );
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save source'),
            )
            .onPressed,
        isNull,
      );
      c.read(currentUserProvider.notifier).state = null;
      await t.pumpAndSettle();
      expect(find.text('Meal'), findsNothing);
      expect(find.text('Owner or manager access required'), findsOneWidget);
      expect(f.saved, isEmpty);
    },
  );
  testWidgets(
    'Arabic narrow 2x layout remains usable without saving implicitly',
    (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final f = FakeConfig();
      await show(t, f, ar: true);
      await pick(t, 'Meal', DropdownButtonFormField<int>);
      await pick(t, 'دون تتبع', DropdownButtonFormField<OrderStockSource>);
      await t.scrollUntilVisible(
        find.text('حفظ المصدر'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.ensureVisible(find.text('حفظ المصدر'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(f.saved, isEmpty);
    },
  );
  testWidgets('invalid stored source does not imply a stock mode or crash', (
    t,
  ) async {
    final f = FakeConfig()..storedSource = 'invalid';
    await show(t, f);
    await pick(t, 'Meal', DropdownButtonFormField<int>);
    expect(t.takeException(), isNull);
    expect(
      t
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Save source'),
          )
          .onPressed,
      isNull,
    );
    expect(f.saved, isEmpty);
  });
}
