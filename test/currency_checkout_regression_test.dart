import 'package:cave_restaurants/core/models/offered_payment_snapshot.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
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

  OfferedPaymentSnapshot offer(String method, {double rate = 3}) =>
      OfferedPaymentSnapshot(
        baseCurrency: 'USD',
        displayCurrency: 'EUR',
        method: method,
        totalBase: 2,
        currencies: [
          const CurrencyEntity(
            code: 'USD',
            name: 'Dollar',
            symbol: r'$',
            rateToBase: 1,
          ),
          CurrencyEntity(
            code: 'EUR',
            name: 'Euro',
            symbol: 'E',
            rateToBase: rate,
          ),
        ],
        whishPhone: method == 'whish' ? 'FAKE-QA-RECIPIENT' : null,
      );
  IngredientCheckoutPayload attach(
    IngredientCheckoutPayload p,
    OfferedPaymentSnapshot quote,
  ) => IngredientCheckoutPayload.decode(
    jsonEncode({
      ...jsonDecode(p.encode()) as Map<String, dynamic>,
      'offeredPayment': quote.toJson(),
    }),
  );
  OrderTenderEntity row(
    OfferedPaymentSnapshot o,
    String kind,
    String code,
    double amount,
  ) => OrderTenderEntity(
    id: 0,
    orderId: 0,
    kind: kind,
    currencyCode: code,
    amount: amount,
    amountInBase: convertAmountStrict(
      amount: amount,
      fromCode: code,
      toCode: 'USD',
      currencies: o.currencies,
    ),
  );
  IngredientCheckoutPayload settlement(
    IngredientCheckoutPayload p,
    List<OrderTenderEntity> rows, {
    String? method,
  }) => IngredientCheckoutPayload.decode(
    jsonEncode({
      ...jsonDecode(p.encode()) as Map<String, dynamic>,
      'paidAmount': p.offeredPayment!.settlementPaid(rows),
      'paymentMethod': method ?? p.paymentMethod,
      'tenderRows': rows.map((r) => r.toMap()).toList(),
    }),
  );

  for (final method in ['cash', 'card', 'whish', 'due']) {
    test(
      'frozen $method settlement survives FX edit reopen and original-key replay',
      () async {
        final o = offer(method);
        await getDb().insert(
          'currencies',
          o.currencies.singleWhere((c) => c.code == 'EUR').toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        final p = attach(await methodBasis(method), o);
        final entry = await coordinator().beginTender(p);
        expect(
          await getDb().update(
            'currencies',
            {'rate_to_base': 99},
            where: 'code=?',
            whereArgs: ['EUR'],
          ),
          1,
        );
        final rows =
            method == 'due'
                ? <OrderTenderEntity>[]
                : method == 'cash'
                ? [
                  row(o, 'tender', 'USD', 1),
                  row(o, 'tender', 'EUR', 6),
                  row(o, 'change', 'EUR', 3),
                ]
                : [row(o, 'tender', 'EUR', method == 'card' ? 3 : 6)];
        final finalPayload = settlement(
          p,
          rows,
          method: method == 'cash' ? 'mixed' : method,
        );
        await coordinator().recordTender(
          expectedRequestKey: entry.requestKey,
          payload: finalPayload,
        );
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        final sale = await coordinator().resume(
          expectedRequestKey: entry.requestKey,
        );
        expect(sale.paymentMethod, method == 'cash' ? 'mixed' : method);
        expect(
          sale.paidAmount,
          method == 'card'
              ? 1
              : method == 'due'
              ? 0
              : 2,
        );
        expect(
          sale.dueAmount,
          method == 'card'
              ? 1
              : method == 'due'
              ? 2
              : 0,
        );
        expect(
          (await finalPayload.commit(
            OrderService.forIngredientQualification(),
            entry.requestKey,
          )).id,
          sale.id,
        );
        expect(await getDb().query('orders'), hasLength(1));
        expect(await getDb().query('order_tenders'), hasLength(rows.length));
        expect(await stock(finished.id), 0);
        expect(
          await RestaurantIngredientService(getDb()).balanceMicroUnits(flour),
          90000000,
        );
        final durable =
            (await getDb().query(IngredientPaymentJournal.table)).single;
        expect(durable['final_payload'], finalPayload.encode());
      },
    );
  }
  test('changed snapshot cannot replace original intent', () async {
    final p = attach(await methodBasis('card'), offer('card'));
    final entry = await coordinator().beginTender(p);
    final altered = attach(p, offer('card', rate: 4));
    await expectLater(
      coordinator().recordTender(
        expectedRequestKey: entry.requestKey,
        payload: settlement(altered, [
          row(altered.offeredPayment!, 'tender', 'EUR', 4),
        ]),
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
  });
  test(
    'legacy payload and request remain byte-stable without optional snapshot',
    () async {
      final p = await methodBasis('card');
      final before = p.encode();
      final manifest = p.saleManifest('USD');
      expect(before, isNot(contains('offeredPayment')));
      expect(manifest, isNot(contains('offeredPayment')));
      expect(IngredientCheckoutPayload.decode(before).encode(), before);
      expect(p.withRecipes(p.ingredientRecipeVersions).encode(), before);
      final entry = await coordinator().beginTender(p);
      final legacyPaid = paid(p);
      await coordinator().recordTender(
        expectedRequestKey: entry.requestKey,
        payload: legacyPaid,
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final first = await coordinator().resume(
        expectedRequestKey: entry.requestKey,
      );
      expect(
        (await legacyPaid.commit(
          OrderService.forIngredientQualification(),
          entry.requestKey,
        )).id,
        first.id,
      );
      expect(
        (await getDb().query(
          IngredientPaymentJournal.table,
        )).single['final_payload'],
        legacyPaid.encode(),
      );
    },
  );
  test('Whish rounded offered total preserves full base economics', () async {
    final o = offer('whish', rate: 1.333333);
    final p = attach(await methodBasis('whish'), o);
    final rows = [row(o, 'tender', 'EUR', 2.67)];
    final entry = await coordinator().beginTender(p);
    await coordinator().recordTender(
      expectedRequestKey: entry.requestKey,
      payload: settlement(p, rows),
    );
    final sale = await coordinator().resume(
      expectedRequestKey: entry.requestKey,
    );
    expect(sale.paidAmount, 2);
    expect(sale.dueAmount, 0);
    expect(sale.paymentMethod, 'whish');
    final stored = (await getDb().query('order_tenders')).single;
    expect(stored['amount'], 2.67);
    expect(stored['amount_in_base'], rows.single.amountInBase);
  });
  test('malformed rates fail before intent construction', () async {
    for (final rate in [0.0, -1.0, double.nan, double.infinity, 1e300]) {
      expect(() => offer('cash', rate: rate), throwsArgumentError);
    }
    await IngredientPaymentJournal(getDb()).ensureSchema();
    expect(await getDb().query(IngredientPaymentJournal.table), isEmpty);
  });
  test(
    'cash preserves aggregate rounding rather than rounding each foreign row',
    () async {
      final o = offer('cash');
      final p = attach(await methodBasis('cash'), o);
      final rows = [
        row(o, 'tender', 'USD', 1.99),
        for (var i = 0; i < 3; i++) row(o, 'tender', 'EUR', 0.01),
      ];
      final draft = settlement(p, rows, method: 'mixed');
      expect(draft.paidAmount, 2);
      final entry = await coordinator().beginTender(p);
      await coordinator().recordTender(
        expectedRequestKey: entry.requestKey,
        payload: draft,
      );
      final sale = await coordinator().resume(
        expectedRequestKey: entry.requestKey,
      );
      expect(sale.paidAmount, 2);
      expect(sale.dueAmount, 0);
      expect(await getDb().query('order_tenders'), hasLength(4));
      expect(await stock(finished.id), 0);
    },
  );
}
