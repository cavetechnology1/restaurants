import 'package:cave_restaurants/core/services/order_service.dart';
import 'dart:convert';
import 'package:cave_restaurants/core/services/product_stock_config.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'package:cave_restaurants/core/services/ingredient_payment_journal.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory root;
  late PathProviderPlatform originalPaths;
  late ProductEntity finished, recipeProduct;
  late int actor;
  late String flour, recipe;
  Database getDb() => AppDatabase.instance.db;
  Future<num> stock(int id) async =>
      (await getDb().query(
            'products',
            where: 'id=?',
            whereArgs: [id],
          )).single['stock_qty']
          as num;
  setUp(() async {
    root = await Directory.systemTemp.createTemp(
      'restaurants-stock-atomicity-',
    );
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    actor = (await getDb().query('users', limit: 1)).single['id'] as int;
    Future<ProductEntity> add(String name) async {
      final id = await getDb().insert('products', {
        'name': name,
        'sku': name,
        'barcode': name,
        'sell_price': 1,
        'stock_qty': 1,
      });
      return ProductEntity.fromMap(
        (await getDb().query(
          'products',
          where: 'id=?',
          whereArgs: [id],
        )).single,
      );
    }

    finished = await add('QA finished');
    recipeProduct = await add('QA recipe');
    final ingredients = RestaurantIngredientService(getDb());
    flour = await ingredients.createIngredient(
      'QA flour',
      IngredientMeasure.mass,
    );
    await ingredients.recordMovement(
      ingredientId: flour,
      delta: IngredientQuantity.parse('100', IngredientUnit.gram),
      reason: IngredientMovementReason.opening,
      sourceReference: 'fake opening',
      idempotencyKey: 'qa-opening',
    );
    recipe = await ingredients.createRecipeVersion(recipeProduct.id, [
      IngredientRecipeLine(
        ingredientId: flour,
        quantity: IngredientQuantity.parse('10', IngredientUnit.gram),
      ),
    ]);
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = originalPaths;
    expect(await root.exists(), true);
    await root.delete(recursive: true);
  });

  Future<IngredientCheckoutPayload> basis() async {
    await getDb().update('shop_profile', {'track_stock': 1}, where: 'id=1');
    final config = ProductStockConfig(getDb());
    await config.save(
      actorId: actor,
      productId: recipeProduct.id,
      selection: OrderStockSelection(
        OrderStockSource.recipe,
        recipeVersionId: recipe,
      ),
    );
    final sources = await config.resolve(
      actorId: actor,
      productIds: {recipeProduct.id, finished.id},
    );
    return IngredientCheckoutPayload(
      items: [
        CartItem(product: recipeProduct, qty: 1, unitPrice: 1),
        CartItem(product: finished, qty: 1, unitPrice: 1),
      ],
      userId: actor,
      discountAmount: 0,
      taxAmount: 0,
      paidAmount: 0,
      paymentMethod: 'cash',
      currencyCode: 'USD',
      exchangeRate: 1,
      decimalPlaces: 2,
      ingredientRecipeVersions: {},
      stockSources: sources,
    );
  }

  IngredientCheckoutCoordinator coordinator() =>
      IngredientCheckoutCoordinator.forQualification(
        currentUser:
            () => UserSession(
              id: actor,
              username: 'qa',
              displayName: 'QA',
              role: 'owner',
            ),
      );
  IngredientCheckoutPayload paid(IngredientCheckoutPayload p) =>
      IngredientCheckoutPayload.decode(
        jsonEncode({
          ...jsonDecode(p.encode()) as Map<String, dynamic>,
          'paidAmount': 2.0,
          'tenderRows': [
            const OrderTenderEntity(
              id: 0,
              orderId: 0,
              kind: 'tender',
              currencyCode: 'USD',
              amount: 2,
              amountInBase: 2,
            ).toMap(),
          ],
        }),
      );

  Future<IngredientCheckoutPayload> methodBasis(
    String method, {
    bool customer = true,
  }) async {
    final original = await basis();
    final id =
        customer
            ? await getDb().insert('customers', {
              'name': 'Fake credit customer',
            })
            : null;
    return IngredientCheckoutPayload.decode(
      jsonEncode({
        ...jsonDecode(original.encode()) as Map<String, dynamic>,
        'paymentMethod': method,
        'customerId': id,
      }),
    );
  }

  for (final method in ['card', 'due', 'whish']) {
    test(
      '$method unknown intent survives reopen and explicit no-payment tombstone blocks sale',
      () async {
        final p = await methodBasis(method);
        final entry = await coordinator().beginTender(p);
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        final journal =
            (await getDb().query(IngredientPaymentJournal.table)).single;
        expect(
          (jsonDecode(journal['basis'] as String) as Map)['paymentMethod'],
          method,
        );
        expect(journal['final_payload'], isNull);
        expect(await getDb().query('orders'), isEmpty);
        expect(await stock(finished.id), 1);
        await coordinator().declareNoCash(
          expectedRequestKey: entry.requestKey,
          reason: 'Fake operator confirms no external payment or credit sale',
        );
        expect(
          (await getDb().query(
            IngredientPaymentJournal.table,
          )).single['terminal_kind'],
          'no_payment',
        );
        final finalPayload = method != 'due' ? paid(p) : p;
        await expectLater(
          coordinator().recordTender(
            expectedRequestKey: entry.requestKey,
            payload: finalPayload,
          ),
          throwsStateError,
        );
        await expectLater(
          finalPayload.commit(
            OrderService.forIngredientQualification(),
            entry.requestKey,
          ),
          throwsStateError,
        );
        expect(await getDb().query('orders'), isEmpty);
        expect(await stock(finished.id), 1);
        expect(
          await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
          100000000,
        );
      },
    );
    test(
      '$method recorded original settlement commits once across reopen and replay',
      () async {
        final p = await methodBasis(method);
        final entry = await coordinator().beginTender(p);
        final finalPayload = method != 'due' ? paid(p) : p;
        await coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: finalPayload,
        );
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        final sale = await coordinator().resume(
          expectedRequestKey: entry.requestKey,
        );
        expect(
          (await finalPayload.commit(
            OrderService.forIngredientQualification(),
            entry.requestKey,
          )).id,
          sale.id,
        );
        expect(sale.paymentMethod, method);
        expect(await getDb().query('orders'), hasLength(1));
        expect(await stock(finished.id), 0);
        expect(
          await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
          90000000,
        );
        expect(
          await getDb().query('order_tenders'),
          method == 'due' ? isEmpty : hasLength(1),
        );
        if (method == 'due') {
          expect(sale.paidAmount, 0);
          expect(sale.dueAmount, 2);
          await OrderService().recordDuePayment(
            orderId: sale.id,
            amount: 2,
            method: 'cash',
            userId: actor,
            operationId: 'fake-later-due-payment',
          );
          await OrderService().recordDuePayment(
            orderId: sale.id,
            amount: 2,
            method: 'cash',
            userId: actor,
            operationId: 'fake-later-due-payment',
          );
          expect(await stock(finished.id), 0);
          expect(
            await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
            90000000,
          );
        }
      },
    );
  }
  test(
    'due guest rejected before intent and card cannot switch to cash during record',
    () async {
      final guest = await methodBasis('due', customer: false);
      await expectLater(coordinator().beginTender(guest), throwsArgumentError);
      final p = await methodBasis('card');
      final entry = await coordinator().beginTender(p);
      final wrong = IngredientCheckoutPayload.decode(
        jsonEncode({
          ...jsonDecode(paid(p).encode()) as Map<String, dynamic>,
          'paymentMethod': 'cash',
        }),
      );
      await expectLater(
        coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: wrong,
        ),
        throwsStateError,
      );
      expect(
        (await getDb().query(
          IngredientPaymentJournal.table,
        )).single['final_payload'],
        isNull,
      );
      expect(await getDb().query('orders'), isEmpty);
    },
  );
  for (final amount in [1.0, 3.0]) {
    test(
      'card observed $amount preserved with exact due and no repeat stock',
      () async {
        final p = await methodBasis('card');
        final entry = await coordinator().beginTender(p);
        final observed = IngredientCheckoutPayload.decode(
          jsonEncode({
            ...jsonDecode(p.encode()) as Map<String, dynamic>,
            'paidAmount': amount,
            'tenderRows': [
              OrderTenderEntity(
                id: 0,
                orderId: 0,
                kind: 'tender',
                currencyCode: 'USD',
                amount: amount,
                amountInBase: amount,
              ).toMap(),
            ],
          }),
        );
        await coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: observed,
        );
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        final sale = await coordinator().resume(
          expectedRequestKey: entry.requestKey,
        );
        expect(sale.paidAmount, amount);
        expect(sale.dueAmount, amount < 2 ? 2 - amount : 0);
        expect(sale.status, amount < 2 ? 'due' : 'completed');
        expect(
          (await observed.commit(
            OrderService.forIngredientQualification(),
            entry.requestKey,
          )).id,
          sale.id,
        );
        expect(
          (await getDb().query('order_tenders')).single['amount_in_base'],
          amount,
        );
        if (amount < 2) {
          await OrderService().recordDuePayment(
            orderId: sale.id,
            amount: 2 - amount,
            method: 'cash',
            userId: actor,
            operationId: 'fake-partial-card-balance',
          );
        }
        expect(await stock(finished.id), 0);
        expect(
          await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
          90000000,
        );
        expect(await getDb().query('orders'), hasLength(1));
        expect(
          await getDb().query('ingredient_sale_consumption_v1'),
          hasLength(1),
        );
      },
    );
  }

  Future<OrderEntity> ordinarySale() => OrderService().createOrder(
    items: [CartItem(product: finished, qty: 1, unitPrice: 1)],
    userId: actor,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: 1,
    paymentMethod: 'cash',
    currencyCode: 'USD',
    exchangeRate: 1,
  );

  test(
    'ordinary service cannot bypass pending journal while mode is OFF',
    () async {
      final original = await methodBasis('card');
      final entry = await coordinator().beginTender(original);
      await expectLater(ordinarySale(), throwsStateError);
      expect(await stock(finished.id), 1);
      expect(await getDb().query('orders'), isEmpty);
      await coordinator().declareNoCash(
        expectedRequestKey: entry.requestKey,
        reason: 'Fake terminal checked, no payment',
      );
      await ordinarySale();
      expect(await stock(finished.id), 0);
      expect(await getDb().query('orders'), hasLength(1));
    },
  );

  test(
    'ordinary service cannot bypass a legacy pending attempt without journal',
    () async {
      final original = paid(await basis());
      final attempt = await coordinator().prepare(original);
      await expectLater(ordinarySale(), throwsStateError);
      expect(await getDb().query('orders'), isEmpty);
      expect(await stock(finished.id), 1);
      final recovery = IngredientCheckoutCoordinator.forRecovery(
        currentUser:
            () => UserSession(
              id: actor,
              username: 'qa',
              displayName: 'QA',
              role: 'owner',
            ),
      );
      final sale = await recovery.resume(
        expectedRequestKey: attempt.requestKey,
      );
      expect(sale.totalAmount, 2);
      expect(await getDb().query('orders'), hasLength(1));
    },
  );

  test(
    'recovery-only authority rejects new requests but resumes original receipt once',
    () async {
      final original = await methodBasis('card');
      final recovery = IngredientCheckoutCoordinator.forRecovery(
        currentUser:
            () => UserSession(
              id: actor,
              username: 'qa',
              displayName: 'QA',
              role: 'owner',
            ),
      );
      await expectLater(recovery.beginTender(original), throwsStateError);
      await expectLater(recovery.prepare(paid(original)), throwsStateError);
      final entry = await coordinator().beginTender(original);
      await recovery.recordTender(
        expectedRequestKey: entry.requestKey,
        payload: paid(original),
      );
      final receipt = await recovery.resume(
        expectedRequestKey: entry.requestKey,
      );
      expect(receipt.paidAmount, 2);
      expect(await stock(finished.id), 0);
      expect(await getDb().query('orders'), hasLength(1));
      final foreign = IngredientCheckoutCoordinator.forRecovery(
        currentUser:
            () => UserSession(
              id: actor + 99,
              username: 'other',
              displayName: 'Other',
              role: 'owner',
            ),
      );
      await expectLater(foreign.unresolvedPayment(), throwsStateError);
      expect(await getDb().query('orders'), hasLength(1));
    },
  );
  test(
    'Whish rejects partial overpayment and changed method without attaching settlement',
    () async {
      final p = await methodBasis('whish');
      final entry = await coordinator().beginTender(p);
      for (final amount in [1.0, 3.0, 2.001, 1e100]) {
        final map = jsonDecode(paid(p).encode()) as Map<String, dynamic>;
        map['paidAmount'] = amount;
        map['tenderRows'] = [
          OrderTenderEntity(
            id: 0,
            orderId: 0,
            kind: 'tender',
            currencyCode: 'USD',
            amount: amount,
            amountInBase: amount,
          ).toMap(),
        ];
        await expectLater(
          coordinator().recordTender(
            expectedRequestKey: entry.requestKey,
            payload: IngredientCheckoutPayload.decode(jsonEncode(map)),
          ),
          throwsArgumentError,
        );
      }
      for (final tender in [
        {'amount': 2.001, 'amount_in_base': 2.0},
        {'amount': 2.0, 'amount_in_base': 2.001},
        {'amount': 2.0, 'amount_in_base': 2.0, 'currency_code': 'EUR'},
      ]) {
        final invalid = jsonDecode(paid(p).encode()) as Map<String, dynamic>;
        final rows = invalid['tenderRows'] as List;
        invalid['tenderRows'] = [
          {...rows.single as Map<String, dynamic>, ...tender},
        ];
        await expectLater(
          coordinator().recordTender(
            expectedRequestKey: entry.requestKey,
            payload: IngredientCheckoutPayload.decode(jsonEncode(invalid)),
          ),
          throwsArgumentError,
        );
      }
      final map = jsonDecode(paid(p).encode()) as Map<String, dynamic>;
      map['paymentMethod'] = 'card';
      await expectLater(
        coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: IngredientCheckoutPayload.decode(jsonEncode(map)),
        ),
        throwsStateError,
      );
      expect(
        (await getDb().query(
          IngredientPaymentJournal.table,
        )).single['final_payload'],
        isNull,
      );
      expect(await getDb().query('orders'), isEmpty);
      expect(await stock(finished.id), 1);
      expect(
        await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
        100000000,
      );
    },
  );
}
