import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_adapter.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
// Restaurants: a table's bill is kept on this computer, kitchen tickets
// only carry what's new, QR orders added to a bill count as sent, and
// paying closes the bill. Real database (same setup as the migration tests).
import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory temp;
  late ProductEntity tea;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_tabs_');
    PathProviderPlatform.instance = _FakePathProvider(temp.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    final db = AppDatabase.instance.db;
    Future<ProductEntity> add(String name, double price) async {
      final id = await db.insert('products', {
        'name': name,
        'sku': name,
        'barcode': '',
        'sell_price': price,
      });
      return ProductEntity.fromMap(
        (await db.query('products', where: 'id = ?', whereArgs: [id])).single,
      );
    }

    tea = await add('Tea', 2);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  late RestaurantIngredientService ingredients;
  late String flour;
  late String recipe;
  setUp(() async {
    ingredients = RestaurantIngredientService(AppDatabase.instance.db);
    flour = await ingredients.createIngredient('Flour', IngredientMeasure.mass);
    await ingredients.recordMovement(
      ingredientId: flour,
      delta: IngredientQuantity.parse('1000', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'fake opening',
      idempotencyKey: 'opening',
    );
    recipe = await ingredients.createRecipeVersion(tea.id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('25', IngredientUnit.gram),
      ),
    ]);
    await AppDatabase.instance.db.update('shop_profile', {
      'track_stock': 0,
    }, where: 'id=1');
    await AppDatabase.instance.db.update(
      'products',
      {'stock_qty': 20},
      where: 'id=?',
      whereArgs: [tea.id],
    );
  });

  UserSession? actor;
  setUp(() async {
    final user =
        (await AppDatabase.instance.db.query('users', limit: 1)).single;
    actor = UserSession(
      id: user['id'] as int,
      username: 'tester',
      displayName: 'Tester',
      role: 'owner',
    );
  });
  IngredientCheckoutPayload payload({
    String? selectedRecipe,
    double qty = 2,
    String paymentMethod = 'cash',
    Map<int, String>? recipeSelection,
    List<OrderTenderEntity> tenderRows = const [],
  }) => IngredientCheckoutPayload(
    items: [
      CartItem(product: tea, qty: qty, unitPrice: 2, note: 'frozen note'),
    ],
    userId: actor!.id,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: 4,
    paymentMethod: paymentMethod,
    currencyCode: 'USD',
    exchangeRate: 1,
    decimalPlaces: 2,
    tenderRows: tenderRows,
    ingredientRecipeVersions:
        recipeSelection ?? {tea.id: selectedRecipe ?? recipe},
  );

  LocalIngredientCheckoutAdapter adapter() =>
      LocalIngredientCheckoutAdapter.forQualification(currentUser: () => actor);
  test(
    'committed observer records outcome before actor-change rejection',
    () async {
      final originalActor = actor;
      final events = <String>[];
      final a = LocalIngredientCheckoutAdapter.forQualification(
        currentUser: () => actor,
        onCommitted: (receipt, key) {
          events.add('$key:${receipt.id}');
          actor = null;
        },
      );
      final attempt = await a.prepare(payload(), {tea.id: recipe});
      await expectLater(
        a.resume(expectedRequestKey: attempt.requestKey),
        throwsStateError,
      );
      expect(events, hasLength(1));
      expect(events.single.startsWith('${attempt.requestKey}:'), true);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      actor = originalActor;
      expect(await adapter().pending(), isNull);
      await expectLater(
        a.resume(expectedRequestKey: attempt.requestKey),
        throwsStateError,
      );
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(events, hasLength(1));
    },
  );
  test('abandoned key stays unusable after reopen and new checkout', () async {
    final p = payload();
    final first = await adapter().prepare(p, {tea.id: recipe});
    await adapter().abandon(
      expectedRequestKey: first.requestKey,
      reason: 'No sale completed',
    );
    expect(await adapter().pending(), isNull);
    expect(await ingredients.balanceMicroUnits(flour), 1000000000);
    await AppDatabase.instance.close();
    await AppDatabase.instance.init();
    ingredients = RestaurantIngredientService(AppDatabase.instance.db);
    final second = await adapter().prepare(p, {tea.id: recipe});
    await expectLater(
      p.commit(OrderService.forIngredientQualification(), first.requestKey),
      throwsStateError,
    );
    expect((await adapter().pending())!.requestKey, second.requestKey);
    await adapter().resume(expectedRequestKey: second.requestKey);
    expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    expect(await ingredients.balanceMicroUnits(flour), 950000000);
  });
  test(
    'sale versus abandon race has one terminal outcome and no extra movement',
    () async {
      final first = await adapter().prepare(payload(), {tea.id: recipe});
      Future<bool> attempt(Future<Object?> action) async {
        try {
          await action;
          return true;
        } catch (_) {
          return false;
        }
      }

      final outcomes = await Future.wait([
        attempt(
          adapter().abandon(
            expectedRequestKey: first.requestKey,
            reason: 'Cancel before commit',
          ),
        ),
        attempt(adapter().resume(expectedRequestKey: first.requestKey)),
      ]);
      expect(outcomes.where((v) => v), hasLength(1));
      final orders = await AppDatabase.instance.db.query('orders');
      expect(
        await ingredients.balanceMicroUnits(flour),
        orders.isEmpty ? 1000000000 : 950000000,
      );
      expect(await adapter().pending(), isNull);
    },
  );
  test(
    'real local adapter selects explicit recipe then recovers immutable checkout',
    () async {
      final choices = await adapter().recipes({tea.id});
      expect(choices.single.recipeId, recipe);
      expect(choices.single.summary, contains('25 g'));
      final draft = payload(recipeSelection: {});
      final attempt = await adapter().prepare(draft, {
        tea.id: choices.single.recipeId,
      });
      expect(draft.ingredientRecipeVersions, isEmpty);
      final pending = await adapter().pending();
      expect(pending!.requestKey, attempt.requestKey);
      expect(pending.amount, '4.00');
      expect(pending.itemsSummary, contains('Tea'));
      await adapter().resume(expectedRequestKey: pending.requestKey);
      expect(await adapter().pending(), isNull);
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
    },
  );
  test(
    'stale displayed request cannot execute a newer pending checkout',
    () async {
      final first = await adapter().prepare(payload(), {tea.id: recipe});
      await adapter().resume(expectedRequestKey: first.requestKey);
      final second = await adapter().prepare(payload(), {tea.id: recipe});
      expect(second.requestKey, isNot(first.requestKey));
      await expectLater(
        adapter().resume(expectedRequestKey: first.requestKey),
        throwsStateError,
      );
      expect((await adapter().pending())!.requestKey, second.requestKey);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      await adapter().resume(expectedRequestKey: second.requestKey);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(2));
      expect(await ingredients.balanceMicroUnits(flour), 900000000);
    },
  );
  test(
    'adapter default disabled and different actor cannot view pending details',
    () async {
      final disabled = LocalIngredientCheckoutAdapter(currentUser: () => actor);
      await expectLater(disabled.recipes({tea.id}), throwsStateError);
      await adapter().prepare(payload(), {tea.id: recipe});
      actor = const UserSession(
        id: 999,
        username: 'other',
        displayName: 'Other',
        role: 'cashier',
      );
      await expectLater(adapter().pending(), throwsStateError);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    },
  );
  IngredientCheckoutPayload unpaid() {
    final map = jsonDecode(payload().encode()) as Map<String, dynamic>;
    map['paidAmount'] = 0;
    return IngredientCheckoutPayload.decode(jsonEncode(map));
  }

  IngredientCheckoutPayload receivedTender() => payload(
    tenderRows: [
      const OrderTenderEntity(
        id: 0,
        orderId: 0,
        kind: 'tender',
        currencyCode: 'USD',
        amount: 4,
        amountInBase: 4,
      ),
    ],
  );

  test(
    'adapter journal persists unpaid barrier through reopen and explicit no-cash review',
    () async {
      final entry = await adapter().beginTender(unpaid());
      expect((await adapter().paymentJournal())!.awaitingTender, true);
      await expectLater(adapter().beginTender(unpaid()), throwsStateError);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final recovered = (await adapter().paymentJournal())!;
      expect(recovered.entry.requestKey, entry.requestKey);
      expect(recovered.basis.paidAmount, 0);
      expect(recovered.basis.tenderRows, isEmpty);
      expect(recovered.receipt, isNull);
      await adapter().declareNoCash(
        expectedRequestKey: entry.requestKey,
        reason: 'Operator confirms no cash received in fake test',
      );
      expect(await adapter().paymentJournal(), isNull);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      await expectLater(
        adapter().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: receivedTender(),
        ),
        throwsStateError,
      );
    },
  );

  test(
    'adapter journal remains after receipt acknowledgement and reopen until explicit review',
    () async {
      final entry = await adapter().beginTender(unpaid());
      await adapter().recordTender(
        expectedRequestKey: entry.requestKey,
        payload: receivedTender(),
      );
      final receipt = await adapter().resume(
        expectedRequestKey: entry.requestKey,
      );
      expect(await adapter().pending(), isNull);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final recovered = (await adapter().paymentJournal())!;
      expect(recovered.entry.requestKey, entry.requestKey);
      expect(recovered.receipt!.id, receipt.id);
      expect(recovered.awaitingTender, false);
      await expectLater(adapter().beginTender(unpaid()), throwsStateError);
      expect(
        (await adapter().resume(expectedRequestKey: entry.requestKey)).id,
        receipt.id,
      );
      await expectLater(
        adapter().declareNoCash(
          expectedRequestKey: entry.requestKey,
          reason: 'Cannot discard received cash',
        ),
        throwsStateError,
      );
      await adapter().reviewReceipt(
        expectedRequestKey: entry.requestKey,
        orderId: receipt.id,
        reason: 'Reviewed original fake receipt',
      );
      expect(await adapter().paymentJournal(), isNull);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(
        await RestaurantIngredientService(
          AppDatabase.instance.db,
        ).balanceMicroUnits(flour),
        950000000,
      );
      expect(
        await AppDatabase.instance.db.query('ingredient_payment_events_v1'),
        hasLength(3),
      );
    },
  );

  test(
    'different actor cannot view or resolve durable payment journal',
    () async {
      final original = actor;
      final entry = await adapter().beginTender(unpaid());
      actor = const UserSession(
        id: 999,
        username: 'other',
        displayName: 'Other',
        role: 'owner',
      );
      await expectLater(adapter().paymentJournal(), throwsStateError);
      await expectLater(
        adapter().declareNoCash(
          expectedRequestKey: entry.requestKey,
          reason: 'Wrong operator',
        ),
        throwsStateError,
      );
      actor = original;
      expect(
        (await adapter().paymentJournal())!.entry.requestKey,
        entry.requestKey,
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    },
  );
}
