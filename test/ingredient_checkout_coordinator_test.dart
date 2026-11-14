import 'package:cave_restaurants/core/services/ingredient_receipt_service.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/services/ingredient_loyalty_effect.dart';
import 'package:cave_restaurants/core/services/loyalty_cache.dart';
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
  test('invalid tender totals cannot create pending slot', () async {
    final bad = payload(
      tenderRows: [
        const OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'tender',
          currencyCode: 'USD',
          amount: 1,
          amountInBase: 1,
        ),
      ],
    );
    await expectLater(coordinator().prepare(bad), throwsArgumentError);
    expect(await coordinator().pending(), isNull);
    final valid = payload(
      tenderRows: [
        const OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'tender',
          currencyCode: 'USD',
          amount: 5,
          amountInBase: 5,
        ),
        const OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'change',
          currencyCode: 'USD',
          amount: 1,
          amountInBase: 1,
        ),
      ],
    );
    await coordinator().prepare(valid);
    await coordinator().resume();
    expect(await AppDatabase.instance.db.query('order_tenders'), hasLength(2));
  });
  test(
    'unsupported quantity precision and guest due reject before slot',
    () async {
      await expectLater(
        coordinator().prepare(payload(qty: 0.0000001)),
        throwsArgumentError,
      );
      expect(await coordinator().pending(), isNull);
      await expectLater(
        coordinator().prepare(payload(paymentMethod: 'due')),
        throwsArgumentError,
      );
      expect(await coordinator().pending(), isNull);
    },
  );
  test('default coordinator has no storage effects', () async {
    final disabled = IngredientCheckoutCoordinator(currentUser: () => actor);
    await expectLater(disabled.prepare(payload()), throwsStateError);
    expect(
      await AppDatabase.instance.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='ingredient_checkout_attempts_v1'",
      ),
      isEmpty,
    );
  });
  test(
    'frozen payload roundtrip and commit acknowledgement match service manifest',
    () async {
      final p = payload();
      expect(IngredientCheckoutPayload.decode(p.encode()).encode(), p.encode());
      final attempt = await coordinator().prepare(p);
      final receipt = await coordinator().resume();
      expect(receipt.totalAmount, 4);
      expect(await coordinator().pending(), isNull);
      final request =
          (await AppDatabase.instance.db.query(
            'restaurant_sale_requests_v1',
          )).single;
      expect(request['request_key'], attempt.requestKey);
      expect(request['manifest'], p.saleManifest(receipt.currencyCode));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
    },
  );
  test(
    'crash after commit before acknowledgement reopens and replays once',
    () async {
      final p = payload();
      final attempt = await coordinator().prepare(p);
      final interrupted = IngredientCheckoutCoordinator.forQualification(
        currentUser: () => actor,
        afterSaleCommit: () async => throw StateError('crash'),
      );
      await expectLater(interrupted.resume(), throwsStateError);
      final first =
          (await AppDatabase.instance.db.query('orders')).single['id'];
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      expect((await coordinator().pending())!.requestKey, attempt.requestKey);
      final receipt = await coordinator().resume();
      expect(receipt.id, first);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await coordinator().pending(), isNull);
    },
  );
  test(
    'restart freezes recipe and product snapshots; unresolved slot rejects replacement',
    () async {
      final p = payload();
      final attempt = await coordinator().prepare(p);
      final newer = await ingredients.createRecipeVersion(tea.id, [
        IngredientRecipeLine(
          ingredientId: flour,
          quantity: IngredientQuantity.parse('50', IngredientUnit.gram),
        ),
      ]);
      await expectLater(
        coordinator().prepare(payload(selectedRecipe: newer)),
        throwsStateError,
      );
      await AppDatabase.instance.db.update(
        'products',
        {'name': 'Changed name', 'cost_price': 999},
        where: 'id=?',
        whereArgs: [tea.id],
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      expect((await coordinator().pending())!.requestKey, attempt.requestKey);
      await coordinator().resume();
      final line = (await AppDatabase.instance.db.query('order_items')).single;
      expect(line['product_name'], 'Tea');
      expect(line['unit_cost'], tea.costPrice);
      expect(
        (await AppDatabase.instance.db.query(
          'ingredient_sale_consumption_v1',
        )).single['recipe_id'],
        recipe,
      );
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
    },
  );
  test(
    'different user cannot resume or replace another user pending attempt',
    () async {
      final p = payload();
      await coordinator().prepare(p);
      final original = actor;
      actor = UserSession(
        id: 999,
        username: 'other',
        displayName: 'Other',
        role: 'owner',
      );
      await expectLater(coordinator().resume(), throwsStateError);
      await expectLater(coordinator().prepare(payload()), throwsStateError);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      actor = original;
      await coordinator().resume();
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    },
  );
  test('concurrent resume returns one receipt and consumes once', () async {
    await coordinator().prepare(payload());
    final results = await Future.wait([
      coordinator().resume(),
      coordinator().resume(),
    ]);
    expect(results[0].id, results[1].id);
    expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    expect(await ingredients.balanceMicroUnits(flour), 950000000);
  });
  test(
    'changed currency or precision blocks uncommitted resume and retains attempt',
    () async {
      final attempt = await coordinator().prepare(payload());
      final db = AppDatabase.instance.db;
      await db.update('shop_profile', {'base_currency': 'EUR'}, where: 'id=1');
      await expectLater(coordinator().resume(), throwsStateError);
      expect((await coordinator().pending())!.requestKey, attempt.requestKey);
      expect(await db.query('orders'), isEmpty);
      await db.update('shop_profile', {'base_currency': 'USD'}, where: 'id=1');
      await db.update(
        'currencies',
        {'decimal_places': 3},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await expectLater(coordinator().resume(), throwsStateError);
      expect((await coordinator().pending())!.requestKey, attempt.requestKey);
      expect(await db.query('orders'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
    },
  );
  test(
    'committed crash reconciles original receipt after currency and precision change',
    () async {
      final attempt = await coordinator().prepare(payload());
      final interrupted = IngredientCheckoutCoordinator.forQualification(
        currentUser: () => actor,
        afterSaleCommit: () async => throw StateError('crash'),
      );
      await expectLater(interrupted.resume(), throwsStateError);
      final db = AppDatabase.instance.db;
      final first = (await db.query('orders')).single;
      final consumption = await db.query('ingredient_sale_consumption_v1');
      await db.update('shop_profile', {'base_currency': 'EUR'}, where: 'id=1');
      await db.update(
        'currencies',
        {'decimal_places': 3},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      ingredients = RestaurantIngredientService(AppDatabase.instance.db);
      expect((await coordinator().pending())!.requestKey, attempt.requestKey);
      final receipt = await coordinator().resume();
      expect(receipt.id, first['id']);
      expect(receipt.currencyCode, 'USD');
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(
        await AppDatabase.instance.db.query('ingredient_sale_consumption_v1'),
        consumption,
      );
      expect(await ingredients.balanceMicroUnits(flour), 950000000);
      expect(await coordinator().pending(), isNull);
    },
  );
  test(
    'empty missing and wrong-product recipes reject before durable slot',
    () async {
      await expectLater(
        coordinator().prepare(payload(recipeSelection: {})),
        throwsArgumentError,
      );
      await expectLater(
        coordinator().prepare(payload(selectedRecipe: 'unknown')),
        throwsArgumentError,
      );
      final db = AppDatabase.instance.db;
      final other = await db.insert('products', {
        'name': 'Other',
        'sku': 'other',
        'barcode': '',
        'sell_price': 1,
      });
      final wrong = await ingredients.createRecipeVersion(other, [
        IngredientRecipeLine(
          ingredientId: flour,
          quantity: IngredientQuantity.parse('10', IngredientUnit.gram),
        ),
      ]);
      await expectLater(
        coordinator().prepare(payload(selectedRecipe: wrong)),
        throwsArgumentError,
      );
      expect(
        await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE name='ingredient_checkout_attempts_v1'",
        ),
        isEmpty,
      );
      expect(await db.query('orders'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
    },
  );
  test(
    'absent context stays absent and byte canonical across old codec',
    () async {
      final old = payload().encode();
      expect(old, isNot(contains('loyaltyContext')));
      expect(IngredientCheckoutPayload.decode(old).encode(), old);
      expect(
        IngredientCheckoutPayload.decode(
          old,
        ).withRecipes({tea.id: recipe}).encode(),
        old,
      );
    },
  );
  test(
    'frozen loyalty is atomic with sale and retry survives lost response/reopen',
    () async {
      final db = AppDatabase.instance.db;
      final customer = await db.insert('customers', {
        'name': 'Fake loyalty',
        'phone': '12345',
      });
      await PreferencesService().setString(
        'loyalty_cards',
        jsonEncode({
          '12345': {'id': 'card', 'stamps': 10},
        }),
      );
      final map = jsonDecode(payload().encode()) as Map<String, dynamic>;
      map['customerId'] = customer;
      map['loyaltyRedeemed'] = true;
      map['loyaltyContext'] =
          IngredientLoyaltyContext(
            customerId: customer,
            phoneKey: '12345',
            eligible: true,
            settings: const LoyaltySettings(
              enabled: true,
              stampsRequired: 10,
              minOrderAmount: 1,
            ),
          ).toJson();
      final frozen = IngredientCheckoutPayload.decode(jsonEncode(map));
      expect(
        frozen
            .withRecipes({tea.id: recipe})
            .loyaltyContext!
            .settings
            .stampsRequired,
        10,
      );
      final attempt = await coordinator().prepare(frozen);
      await PreferencesService().setString(
        'loyalty_settings',
        jsonEncode(
          const LoyaltySettings(enabled: false, stampsRequired: 99).toJson(),
        ),
      );
      final interrupted = IngredientCheckoutCoordinator.forQualification(
        currentUser: () => actor,
        afterSaleCommit: () async {
          throw StateError('lost reply');
        },
      );
      await expectLater(interrupted.resume(), throwsStateError);
      expect(
        jsonDecode(
          (await PreferencesService().getString('loyalty_cards'))!,
        )['12345']['stamps'],
        1,
      );
      expect((await db.query('ingredient_loyalty_effects_v1')).length, 1);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final receipt = await coordinator().resume();
      expect(receipt, isNotNull);
      expect(
        jsonDecode(
          (await PreferencesService().getString('loyalty_cards'))!,
        )['12345']['stamps'],
        1,
      );
      expect((await AppDatabase.instance.db.query('orders')).length, 1);
      expect(
        (await AppDatabase.instance.db.query(
          'ingredient_loyalty_effects_v1',
        )).length,
        1,
      );
      expect(attempt.payload, contains('loyaltyContext'));
    },
  );
  test('mismatched frozen customer rejects before durable attempt', () async {
    final map = jsonDecode(payload().encode()) as Map<String, dynamic>;
    map['loyaltyContext'] =
        IngredientLoyaltyContext(
          customerId: 99,
          phoneKey: '123',
          eligible: true,
          settings: const LoyaltySettings(),
        ).toJson();
    await expectLater(
      coordinator().prepare(IngredientCheckoutPayload.decode(jsonEncode(map))),
      throwsArgumentError,
    );
    expect(await coordinator().pending(), isNull);
  });
  test(
    'normalized frozen phone and malformed card reject before unpaid journal',
    () async {
      final customer = await AppDatabase.instance.db.insert('customers', {
        'name': 'Fake customer',
        'phone': '+961 03 123 456',
      });
      final context = IngredientLoyaltyContext.fromCheckout(
        customerId: customer,
        phone: '+961 03 123 456',
        eligible: true,
        settings: const LoyaltySettings(enabled: true),
      );
      expect(context.phoneKey, '3123456');
      final map = jsonDecode(payload().encode()) as Map<String, dynamic>;
      map['customerId'] = customer;
      map['paidAmount'] = 0;
      map['loyaltyContext'] = context.toJson();
      final basis = IngredientCheckoutPayload.decode(jsonEncode(map));
      expect(
        basis.withRecipes({tea.id: recipe}).loyaltyContext!.phoneKey,
        '3123456',
      );
      for (final corrupt in [
        'not json',
        jsonEncode({
          '3123456': {'stamps': -1},
        }),
        jsonEncode({
          '3123456': {'stamps': '10'},
        }),
      ]) {
        await PreferencesService().setString('loyalty_cards', corrupt);
        await expectLater(coordinator().beginTender(basis), throwsA(anything));
        expect(await coordinator().unresolvedPayment(), isNull);
        expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      }
      await PreferencesService().setString(
        'loyalty_cards',
        jsonEncode({
          '3123456': {'stamps': 2},
        }),
      );
      final begun = await coordinator().beginTender(basis);
      expect(begun.basis, contains('3123456'));
      map['paidAmount'] = 4;
      map['tenderRows'] = [
        const OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'tender',
          currencyCode: 'USD',
          amount: 4,
          amountInBase: 4,
        ).toMap(),
      ];
      await coordinator().recordTender(
        expectedRequestKey: begun.requestKey,
        payload: IngredientCheckoutPayload.decode(jsonEncode(map)),
      );
      await PreferencesService().setString('loyalty_cards', 'later corruption');
      await expectLater(coordinator().resume(), throwsA(anything));
      expect(
        (await coordinator().unresolvedPayment())!.requestKey,
        begun.requestKey,
      );
      expect((await coordinator().pending())!.requestKey, begun.requestKey);
      expect(await AppDatabase.instance.db.query('orders'), isEmpty);
      expect(await ingredients.balanceMicroUnits(flour), 1000000000);
    },
  );
  test(
    'committed real-schema receipt survives print reservation and reopen',
    () async {
      final map = jsonDecode(payload().encode()) as Map<String, dynamic>;
      map['paidAmount'] = 0;
      final key =
          (await coordinator().beginTender(
            IngredientCheckoutPayload.decode(jsonEncode(map)),
          )).requestKey;
      map['paidAmount'] = 4;
      map['tenderRows'] = [
        const OrderTenderEntity(
          id: 0,
          orderId: 0,
          kind: 'tender',
          currencyCode: 'USD',
          amount: 4,
          amountInBase: 4,
        ).toMap(),
      ];
      await coordinator().recordTender(
        expectedRequestKey: key,
        payload: IngredientCheckoutPayload.decode(jsonEncode(map)),
      );
      final sale = await coordinator().resume();
      final service = IngredientReceiptService(AppDatabase.instance.db);
      final before = await service.load(requestKey: key, actorId: actor!.id);
      expect(before.sale.id, sale.id);
      expect(before.items.single.productName, 'Tea');
      expect(before.tenders.single.amount, 4);
      expect(before.printAttempted, false);
      await service.reservePrint(requestKey: key, actorId: actor!.id);
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final reopened = IngredientReceiptService(AppDatabase.instance.db);
      final after = await reopened.load(requestKey: key, actorId: actor!.id);
      expect(after.sale.id, sale.id);
      expect(after.printAttempted, true);
      await expectLater(
        reopened.reservePrint(requestKey: key, actorId: actor!.id),
        throwsStateError,
      );
      expect((await coordinator().unresolvedPayment())!.requestKey, key);
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
      expect(
        await AppDatabase.instance.db.query('order_tenders'),
        hasLength(1),
      );
      expect(
        await RestaurantIngredientService(
          AppDatabase.instance.db,
        ).balanceMicroUnits(flour),
        950000000,
      );
    },
  );
}
