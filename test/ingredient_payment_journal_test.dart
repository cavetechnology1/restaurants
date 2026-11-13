import 'dart:convert';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
// Restaurants: a table's bill is kept on this computer, kitchen tickets
// only carry what's new, QR orders added to a bill count as sent, and
// paying closes the bill. Real database (same setup as the migration tests).
import 'dart:io';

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
  IngredientCheckoutCoordinator coordinator() =>
      IngredientCheckoutCoordinator.forQualification(currentUser: () => actor);
  IngredientCheckoutPayload unpaid({double qty = 2}) {
    final map = jsonDecode(payload(qty: qty).encode()) as Map<String, dynamic>;
    map['paidAmount'] = 0;
    return IngredientCheckoutPayload.decode(jsonEncode(map));
  }

  IngredientCheckoutPayload tender() => payload(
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
    'journal before tender survives reopen and excludes legacy prepare',
    () async {
      final entry = await coordinator().beginTender(unpaid());
      expect(entry.basis, isNot(contains('paidAmount')));
      await expectLater(coordinator().prepare(payload()), throwsStateError);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      expect(
        (await coordinator().unresolvedPayment())!.requestKey,
        entry.requestKey,
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    },
  );
  test(
    'concurrent begin is one global journal and actor change fails closed',
    () async {
      final entries = await Future.wait([
        coordinator()
            .beginTender(unpaid())
            .then<Object>((v) => v)
            .catchError((Object e) => e),
        coordinator()
            .beginTender(unpaid())
            .then<Object>((v) => v)
            .catchError((Object e) => e),
      ]);
      expect(entries.whereType<IngredientPaymentJournalEntry>(), hasLength(1));
      expect(entries.whereType<StateError>(), hasLength(1));
      await expectLater(
        coordinator().beginTender(unpaid(qty: 1)),
        throwsStateError,
      );
      actor = UserSession(
        id: 999,
        username: 'other',
        displayName: 'Other',
        role: 'cashier',
      );
      await expectLater(coordinator().unresolvedPayment(), throwsStateError);
    },
  );
  test(
    'recorded tender binds same key exact basis immutable and no abandon',
    () async {
      final entry = await coordinator().beginTender(unpaid());
      final attempt = await coordinator().recordTender(
        expectedRequestKey: entry.requestKey,
        payload: tender(),
      );
      expect(attempt.requestKey, entry.requestKey);
      expect(
        (await coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: tender(),
        )).requestKey,
        entry.requestKey,
      );
      await expectLater(
        coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: payload(qty: 1, tenderRows: tender().tenderRows),
        ),
        throwsStateError,
      );
      await expectLater(
        coordinator().abandon(
          expectedRequestKey: entry.requestKey,
          reason: 'cancel',
        ),
        throwsStateError,
      );
      await expectLater(
        coordinator().declareNoCash(
          expectedRequestKey: entry.requestKey,
          reason: 'cancel',
        ),
        throwsStateError,
      );
      final db = AppDatabase.instance.db;
      await expectLater(
        db.update(IngredientPaymentJournal.table, {'basis': 'changed'}),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        db.delete(IngredientPaymentJournal.events),
        throwsA(isA<DatabaseException>()),
      );
    },
  );
  test(
    'sale acknowledgment retains journal until explicit durable receipt review',
    () async {
      final entry = await coordinator().beginTender(unpaid());
      await coordinator().recordTender(
        expectedRequestKey: entry.requestKey,
        payload: tender(),
      );
      final receipt = await coordinator().resume(
        expectedRequestKey: entry.requestKey,
      );
      expect(await coordinator().pending(), isNull);
      await AppDatabase.instance.db.update('shop_profile', {
        'base_currency': 'EUR',
      }, where: 'id=1');
      expect(
        (await coordinator().reconcilePaymentReceipt(
          expectedRequestKey: entry.requestKey,
        ))!.id,
        receipt.id,
      );

      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      expect(
        (await coordinator().unresolvedPayment())!.requestKey,
        entry.requestKey,
      );
      await expectLater(coordinator().beginTender(unpaid()), throwsStateError);
      await coordinator().acknowledgePaymentReceipt(
        expectedRequestKey: entry.requestKey,
        orderId: receipt.id,
        reason: 'Receipt and remaining table reviewed',
      );
      expect(await coordinator().unresolvedPayment(), isNull);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      final history = await AppDatabase.instance.db.query(
        IngredientPaymentJournal.events,
      );
      expect(history.map((e) => e['kind']), [
        'begun',
        'tender_recorded',
        'receipt_reviewed',
      ]);
    },
  );
  test(
    'explicit no cash keeps tombstone and direct sale cannot reuse key',
    () async {
      final entry = await coordinator().beginTender(unpaid());
      await coordinator().declareNoCash(
        expectedRequestKey: entry.requestKey,
        reason: 'Operator confirms no cash collected',
      );
      expect(await coordinator().unresolvedPayment(), isNull);
      await expectLater(
        tender().commit(
          // ignore: invalid_use_of_visible_for_testing_member
          OrderService.forIngredientQualification(),
          entry.requestKey,
        ),
        throwsStateError,
      );
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      await expectLater(
        AppDatabase.instance.db.delete(IngredientPaymentJournal.table),
        throwsA(isA<DatabaseException>()),
      );
    },
  );
  test('dangling sale mapping prevents no cash declaration', () async {
    final entry = await coordinator().beginTender(unpaid());
    final db = AppDatabase.instance.db;
    await db.execute(
      'CREATE TABLE restaurant_sale_requests_v1(request_key TEXT PRIMARY KEY,order_id INTEGER,manifest TEXT)',
    );
    await db.insert('restaurant_sale_requests_v1', {
      'request_key': entry.requestKey,
      'order_id': 999,
      'manifest': 'dangling',
    });
    await expectLater(
      coordinator().declareNoCash(
        expectedRequestKey: entry.requestKey,
        reason: 'No cash',
      ),
      throwsStateError,
    );
    expect(await coordinator().unresolvedPayment(), isNotNull);
  });
  Future<Object?> result(Future<dynamic> future) =>
      future.then<Object?>((v) => v).catchError((Object e) => e);
  for (final recordFirst in [true, false]) {
    test('record versus no-cash race recordFirst=$recordFirst', () async {
      final entry = await coordinator().beginTender(unpaid());
      final journal = IngredientPaymentJournal(AppDatabase.instance.db);
      Future<dynamic> record() => journal.recordTender(
        expectedKey: entry.requestKey,
        expectedBasis: entry.basis,
        finalPayload: tender().encode(),
        saleManifest: tender().saleManifest('USD'),
        actorId: actor!.id,
      );
      Future<dynamic> cancel() => journal.declareNoCash(
        expectedKey: entry.requestKey,
        actorId: actor!.id,
        reason: 'Operator declares no cash',
      );
      final results = await Future.wait(
        recordFirst
            ? [result(record()), result(cancel())]
            : [result(cancel()), result(record())],
      );
      expect(results.whereType<StateError>(), hasLength(1));
      final row =
          (await AppDatabase.instance.db.query(
            IngredientPaymentJournal.table,
          )).single;
      final attempts = await AppDatabase.instance.db.query(
        'ingredient_checkout_attempts_v1',
      );
      expect(attempts.length, row['terminal_kind'] == 'no_cash' ? 0 : 1);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
    });
  }
  test(
    'concurrent identical tender attachment creates one attempt and audit event',
    () async {
      final entry = await coordinator().beginTender(unpaid());
      final attempts = await Future.wait([
        coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: tender(),
        ),
        coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: tender(),
        ),
      ]);
      expect(attempts.map((a) => a.requestKey).toSet(), {entry.requestKey});
      expect(
        await AppDatabase.instance.db.query('ingredient_checkout_attempts_v1'),
        hasLength(1),
      );
      expect(
        await AppDatabase.instance.db.query(
          IngredientPaymentJournal.events,
          where: "kind='tender_recorded'",
        ),
        hasLength(1),
      );
    },
  );
  test('journal begin and legacy prepare have one global winner', () async {
    final results = await Future.wait([
      result(coordinator().beginTender(unpaid())),
      result(coordinator().prepare(payload())),
    ]);
    expect(results.whereType<StateError>(), hasLength(1));
    final db = AppDatabase.instance.db;
    expect(
      (await db.query(IngredientPaymentJournal.table)).length +
          (await db.query('ingredient_checkout_attempts_v1')).length,
      1,
    );
  });
  test('stale no-cash key never resolves newer active journal', () async {
    final first = await coordinator().beginTender(unpaid());
    await coordinator().declareNoCash(
      expectedRequestKey: first.requestKey,
      reason: 'No cash collected',
    );
    final next = await coordinator().beginTender(unpaid());
    await expectLater(
      coordinator().declareNoCash(
        expectedRequestKey: first.requestKey,
        reason: 'No cash collected',
      ),
      throwsStateError,
    );
    await expectLater(
      coordinator().acknowledgePaymentReceipt(
        expectedRequestKey: first.requestKey,
        orderId: 1,
        reason: 'Reviewed',
      ),
      throwsStateError,
    );
    expect(
      (await coordinator().unresolvedPayment())!.requestKey,
      next.requestKey,
    );
  });
}
