import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_inventory_provider.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_inventory_screen.dart';

class FakeInventory implements IngredientInventoryRepository {
  int creates = 0, moves = 0, recipes = 0, loads = 0;
  Completer<void>? pending;
  bool fail = false;
  final keys = <String>[];
  String? note;
  @override
  RestaurantIngredientService get service => throw UnimplementedError();
  @override
  Future<IngredientInventoryData> load() async {
    loads++;
    return const IngredientInventoryData(
      [
        {
          'id': 'flour',
          'name': 'طحين',
          'base_unit': 'g',
          'balance_micro': 1234567,
        },
      ],
      [
        {'id': 1, 'name': 'خبز'},
      ],
      [],
    );
  }

  @override
  Future<void> create(String n, IngredientMeasure m) async {
    creates++;
    await pending?.future;
  }

  @override
  Future<void> movement(
    String id,
    IngredientQuantity q,
    IngredientMovementReason r,
    String n,
    String key,
  ) async {
    moves++;
    keys.add(key);
    note = n;
    if (fail) throw StateError('fake');
    await pending?.future;
  }

  @override
  Future<void> recipe(int product, List<IngredientRecipeLine> lines) async {
    recipes++;
    await pending?.future;
  }
}

const manager = UserSession(
  id: 1,
  username: 'm',
  displayName: 'M',
  role: 'manager',
);
void main() {
  Future<ProviderContainer> show(
    WidgetTester t,
    FakeInventory repo, {
    UserSession? user = manager,
    bool arabic = false,
  }) async {
    final container = ProviderContainer(
      overrides: [
        ingredientInventoryRepositoryProvider.overrideWithValue(repo),
      ],
    );
    container.read(currentUserProvider.notifier).state = user;
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(arabic ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const Scaffold(body: IngredientInventoryScreen()),
        ),
      ),
    );
    await t.pumpAndSettle();
    return container;
  }

  test('exact balance formatting does not round', () {
    expect(ingredientDecimal(1234567), '1.234567');
    expect(ingredientDecimal(-1), '-0.000001');
  });
  testWidgets('unauthorized users cannot read or mutate', (t) async {
    final repo = FakeInventory();
    await show(
      t,
      repo,
      user: const UserSession(
        id: 2,
        username: 'c',
        displayName: 'C',
        role: 'cashier',
      ),
    );
    expect(repo.loads, 0);
    expect(find.text('Manager access required'), findsOneWidget);
    expect(find.text('New ingredient'), findsNothing);
  });
  testWidgets('cancel does not write and busy double click writes once', (
    t,
  ) async {
    final repo = FakeInventory();
    await show(t, repo);
    await t.tap(find.text('New ingredient'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(repo.creates, 0);
    await t.tap(find.text('New ingredient'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'Salt');
    repo.pending = Completer<void>();
    await t.tap(find.text('Save'));
    await t.pump();
    await t.tap(find.text('Save'));
    await t.pump();
    expect(repo.creates, 1);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, 'Cancel')).onPressed,
      isNull,
    );
    repo.pending!.complete();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets('actor changes invalidate open dialog', (t) async {
    final repo = FakeInventory();
    final c = await show(t, repo);
    await t.tap(find.text('New ingredient'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'Salt');
    c.read(currentUserProvider.notifier).state = const UserSession(
      id: 3,
      username: 'n',
      displayName: 'N',
      role: 'manager',
    );
    await t.pumpAndSettle();
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed,
      isNull,
    );
    expect(repo.creates, 0);
  });
  testWidgets('failed movement retries stable key and records operator', (
    t,
  ) async {
    final repo = FakeInventory()..fail = true;
    await show(t, repo);
    await t.ensureVisible(find.byIcon(Icons.edit_note));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.edit_note));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).at(0), '2');
    await t.enterText(find.byType(TextField).at(1), 'Counted stock');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    repo.fail = false;
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(repo.keys.length, 2);
    expect(repo.keys[0], repo.keys[1]);
    expect(repo.note, contains('operator:1; Counted stock'));
  });
  testWidgets('Arabic narrow screen and dialog at 2x scale', (t) async {
    await t.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final repo = FakeInventory();
    await show(t, repo, arabic: true);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpAndSettle();
    expect(find.text('المكونات والوصفات'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.text('مكوّن جديد'));
    await t.pumpAndSettle();
    await t.tap(find.text('مكوّن جديد'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(Directionality.of(t.element(find.text('الاسم'))), TextDirection.rtl);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.byIcon(Icons.edit_note),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.ensureVisible(find.byIcon(Icons.edit_note));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.edit_note));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('نسخة وصفة جديدة'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.ensureVisible(find.text('نسخة وصفة جديدة'));
    await t.pumpAndSettle();
    await t.tap(find.text('نسخة وصفة جديدة'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
