import 'package:cave_restaurants/core/models/offered_payment_snapshot.dart';
import 'package:cave_restaurants/core/services/order_stock_provenance.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_coordinator.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/order_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

OrderTenderEntity row(
  double amount, {
  double? base,
  String code = 'USD',
  String kind = 'tender',
}) => OrderTenderEntity(
  id: 0,
  orderId: 0,
  kind: kind,
  currencyCode: code,
  amount: amount,
  amountInBase: base ?? amount,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  late ProductEntity product;
  late int userId;
  final orders = OrderService();
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('fictional-order-tender-');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    await db.update('shop_profile', {
      'track_stock': 1,
      'base_currency': 'USD',
    }, where: 'id=1');
    for (final currency in [
      {
        'code': 'JPY',
        'name': 'Fictional zero-place currency',
        'symbol': 'J',
        'rate_to_base': 3,
        'decimal_places': 0,
      },
      {
        'code': 'FXA',
        'name': 'Fictional FX A',
        'symbol': 'A',
        'rate_to_base': 2,
        'decimal_places': 2,
      },
      {
        'code': 'FXB',
        'name': 'Fictional FX B',
        'symbol': 'B',
        'rate_to_base': 2.5,
        'decimal_places': 2,
      },
    ]) {
      await db.insert('currencies', currency);
    }
    userId = (await db.query('users', limit: 1)).single['id'] as int;
    final id = await db.insert('products', {
      'name': 'Fictional coffee',
      'sku': 'TENDER-ONLY',
      'barcode': 'TENDER-ONLY',
      'stock_qty': 10,
      'sell_price': 4.5,
      'cost_price': 1,
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Future<OrderEntity> sell({
    double paid = 4.5,
    double price = 4.5,
    List<OrderTenderEntity> rows = const [],
  }) => orders.createOrder(
    items: [CartItem(product: product, qty: 1, unitPrice: price)],
    userId: userId,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: paid,
    paymentMethod: 'cash',
    currencyCode: 'USD',
    exchangeRate: 1,
    tenderRows: rows,
  );
  Future<Map<String, Object?>> economicRows() async {
    final db = AppDatabase.instance.db;
    final names = (await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
        ))
        .map((r) => r['name'] as String)
        .where(
          (name) =>
              {
                'orders',
                'order_items',
                'order_tenders',
                'products',
                'stock_movements',
                'inventory_context',
                'sale_recovery',
              }.contains(name) ||
              name.startsWith('ingredient_') ||
              name.startsWith('restaurant_sale_requests') ||
              name.startsWith('order_stock_'),
        );
    return {
      for (final name in names) name: await db.query(name, orderBy: 'rowid'),
    };
  }

  final invalid = <({String name, double paid, List<OrderTenderEntity> rows})>[
    (
      name: 'raw USD 4.505 is not rounded into a different payment',
      paid: 4.51,
      rows: [row(4.505)],
    ),
    (name: 'negative original tender', paid: 0, rows: [row(-1)]),
    (name: 'NaN original tender', paid: 1, rows: [row(double.nan, base: 1)]),
    (
      name: 'infinite original tender',
      paid: 1,
      rows: [row(double.infinity, base: 1)],
    ),
    (
      name: 'negative converted amount',
      paid: 0,
      rows: [row(1, base: -1, code: 'FXA')],
    ),
    (
      name: 'NaN converted amount',
      paid: 1,
      rows: [row(1, base: double.nan, code: 'FXA')],
    ),
    (
      name: 'infinite converted amount',
      paid: 1,
      rows: [row(1, base: double.infinity, code: 'FXA')],
    ),
    (name: 'unknown tender kind', paid: 1, rows: [row(1, kind: 'refund')]),
    (name: 'unknown currency', paid: 1, rows: [row(1, code: 'BAD')]),
    (
      name: 'own zero-place foreign grid',
      paid: 0.5,
      rows: [row(1.5, base: 0.5, code: 'JPY')],
    ),
    (
      name: 'same-base original and conversion disagree',
      paid: 2,
      rows: [row(1, base: 2)],
    ),
    (
      name: 'same-base converted fraction',
      paid: 1,
      rows: [row(1, base: 1.004)],
    ),
    (
      name: 'net does not equal supplied paid amount',
      paid: 4.5,
      rows: [row(5)],
    ),
    (
      name: 'change exceeds tender',
      paid: 0,
      rows: [row(5), row(6, kind: 'change')],
    ),
    (name: 'paid scalar off-grid without rows', paid: 4.505, rows: []),
    (name: 'NaN paid scalar', paid: double.nan, rows: []),
  ];
  for (final value in invalid) {
    test(
      'rejects NEW ${value.name} with no economic or stock effects',
      () async {
        final before = await economicRows();
        await expectLater(
          sell(paid: value.paid, rows: value.rows),
          throwsArgumentError,
        );
        expect(await economicRows(), before);
      },
    );
  }
  for (final places in [0, 1, 2, 3, 4]) {
    test(
      'configured exponent $places accepts its own smallest increment',
      () async {
        await AppDatabase.instance.db.update(
          'currencies',
          {'decimal_places': places},
          where: 'code=?',
          whereArgs: ['USD'],
        );
        final amount = [2.0, 1.1, 1.01, 1.001, 1.0001][places];
        final order = await sell(
          paid: amount,
          price: amount,
          rows: [row(amount)],
        );
        expect(order.currencyDecimalPlaces, places);
        expect(order.paidAmount, amount);
        expect((await orders.getTenders(order.id)).single.amount, amount);
      },
    );
  }
  for (final invalidPlaces in [-1, 5, 2.5, 'invalid']) {
    test(
      'explicit invalid currency metadata $invalidPlaces is not clamped/fallback',
      () async {
        await AppDatabase.instance.db.update(
          'currencies',
          {'decimal_places': invalidPlaces},
          where: 'code=?',
          whereArgs: ['USD'],
        );
        final before = await economicRows();
        await expectLater(sell(rows: [row(4.5)]), throwsArgumentError);
        expect(await economicRows(), before);
      },
    );
  }
  test(
    'foreign converted fractions retain aggregate rounding and raw rows',
    () async {
      final rows = List.generate(3, (_) => row(1, base: 1 / 3, code: 'JPY'));
      final order = await sell(paid: 1, price: 1, rows: rows);
      expect(order.paidAmount, 1);
      final saved = await orders.getTenders(order.id);
      expect(saved, hasLength(3));
      expect(
        saved.every((r) => r.amountInBase == 1 / 3 && r.amount == 1),
        true,
      );
    },
  );
  test(
    'tender and change aggregates round separately before netting',
    () async {
      final order = await sell(
        paid: 0.01,
        price: 0.01,
        rows: [
          row(0.01, base: 0.005, code: 'FXA'),
          row(0.01, base: 0.004, code: 'FXB', kind: 'change'),
        ],
      );
      expect(order.paidAmount, 0.01);
      final saved = await orders.getTenders(order.id);
      expect(saved.map((r) => r.amountInBase), [0.005, 0.004]);
    },
  );
  test(
    'binary representation noise is accepted without rewriting original tender',
    () async {
      final amount = 0.1 + 0.2;
      final order = await sell(paid: 0.3, price: 0.3, rows: [row(amount)]);
      expect(order.paidAmount, 0.3);
      expect((await orders.getTenders(order.id)).single.amount, amount);
    },
  );
  test('existing coherent overpayment policy is preserved', () async {
    final order = await sell(paid: 5, price: 1, rows: [row(5)]);
    expect(order.paidAmount, 5);
    expect(order.totalAmount, 1);
  });
  test(
    'historical anomalous tender reads are not normalized or migrated',
    () async {
      final order = await sell(rows: [row(4.5)]);
      final db = AppDatabase.instance.db;
      await db.update(
        'order_tenders',
        {'amount': 4.505, 'amount_in_base': 4.505},
        where: 'order_id=?',
        whereArgs: [order.id],
      );
      final before = await economicRows();
      final saved = (await orders.getTenders(order.id)).single;
      expect(saved.amount, 4.505);
      expect(saved.amountInBase, 4.505);
      expect(await economicRows(), before);
    },
  );
  Future<OrderEntity> managed({
    String key = 'frozen-payment',
    double amount = 4.505,
    Future<void> Function()? beforeTransaction,
  }) => OrderService.forIngredientQualification(
    beforeIngredientTransaction: beforeTransaction,
  ).createOrder(
    items: [CartItem(product: product, qty: 1, unitPrice: 4.505)],
    userId: userId,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: amount,
    paymentMethod: 'cash',
    currencyCode: 'USD',
    exchangeRate: 1,
    tenderRows: [row(amount)],
    stockSources: {
      product.id: const OrderStockSelection(OrderStockSource.finished),
    },
    ingredientSaleRequestKey: key,
  );
  test(
    'completed ingredient exact replay precedes new precision admission',
    () async {
      final db = AppDatabase.instance.db;
      await db.update(
        'currencies',
        {'decimal_places': 3},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      final original = await managed();
      await db.update(
        'currencies',
        {'decimal_places': 2},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      final before = await economicRows();
      expect((await managed()).id, original.id);
      expect((await orders.getTenders(original.id)).single.amount, 4.505);
      await expectLater(managed(amount: 4.51), throwsStateError);
      expect(await economicRows(), before);
      await AppDatabase.instance.db.update(
        'currencies',
        {'decimal_places': 'invalid'},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      expect((await managed()).id, original.id);
      expect(await economicRows(), before);
      await expectLater(managed(key: 'new-payment'), throwsArgumentError);
      expect(await economicRows(), before);
    },
  );
  test(
    'new invalid ingredient settlement has no second stock or request effect',
    () async {
      final db = AppDatabase.instance.db;
      await db.update(
        'currencies',
        {'decimal_places': 3},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await managed(key: 'valid-initial');
      await db.update(
        'currencies',
        {'decimal_places': 2},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      final before = await economicRows();
      await expectLater(managed(key: 'new-off-grid'), throwsArgumentError);
      expect(await economicRows(), before);
    },
  );
  test(
    'current currency change before new transaction rejects ambiguity',
    () async {
      final db = AppDatabase.instance.db;
      // Warm only the dormant schemas; no pending payment or customer effect.
      await db.update(
        'currencies',
        {'decimal_places': 3},
        where: 'code=?',
        whereArgs: ['USD'],
      );
      await managed(key: 'valid-initial');
      final before = await economicRows();
      await expectLater(
        managed(
          key: 'racing-payment',
          beforeTransaction: () async {
            await db.update(
              'currencies',
              {'decimal_places': 2},
              where: 'code=?',
              whereArgs: ['USD'],
            );
          },
        ),
        throwsArgumentError,
      );
      expect(await economicRows(), before);
    },
  );
  test(
    'invalid new payment never resolves the existing payment-review journal',
    () async {
      final actor = UserSession(
        id: userId,
        username: 'fictional',
        displayName: 'Fictional owner',
        role: 'owner',
      );
      final coordinator = IngredientCheckoutCoordinator.forQualification(
        currentUser: () => actor,
      );
      final payload = IngredientCheckoutPayload(
        items: [CartItem(product: product, qty: 1, unitPrice: 4.5)],
        userId: userId,
        discountAmount: 0,
        taxAmount: 0,
        paidAmount: 0,
        paymentMethod: 'cash',
        currencyCode: 'USD',
        exchangeRate: 1,
        decimalPlaces: 2,
        ingredientRecipeVersions: const {},
        stockSources: {
          product.id: const OrderStockSelection(OrderStockSource.finished),
        },
      );
      final journal = await coordinator.beginTender(payload);
      final before = await economicRows();
      await expectLater(sell(paid: 4.51, rows: [row(4.505)]), throwsStateError);
      expect(
        (await coordinator.unresolvedPayment())!.requestKey,
        journal.requestKey,
      );
      expect(await economicRows(), before);
    },
  );
  OfferedPaymentSnapshot coarseOffer(String method) => OfferedPaymentSnapshot(
    baseCurrency: 'USD',
    displayCurrency: 'EUR',
    method: method,
    totalBase: 2.01,
    currencies: const [
      CurrencyEntity(
        code: 'USD',
        name: 'Fictional dollar',
        symbol: r'$',
        rateToBase: 1,
        decimalPlaces: 2,
      ),
      CurrencyEntity(
        code: 'EUR',
        name: 'Fictional euro',
        symbol: 'E',
        rateToBase: 0.3,
        decimalPlaces: 2,
      ),
    ],
    whishPhone: method == 'whish' ? 'FAKE-QA-RECIPIENT' : null,
  );
  Future<OrderEntity> coarseSale({
    String key = 'coarse-whish',
    String method = 'whish',
    double paid = 2.01,
    double original = 0.6,
    double converted = 2,
    bool attachOffer = true,
  }) => OrderService.forIngredientQualification().createOrder(
    items: [CartItem(product: product, qty: 1, unitPrice: 2.01)],
    userId: userId,
    discountAmount: 0,
    taxAmount: 0,
    paidAmount: paid,
    paymentMethod: method,
    currencyCode: 'USD',
    exchangeRate: 1,
    tenderRows: [row(original, base: converted, code: 'EUR')],
    stockSources: {
      product.id: const OrderStockSelection(OrderStockSource.finished),
    },
    ingredientSaleRequestKey: key,
    offeredPayment: attachOffer ? coarseOffer(method) : null,
  );
  test(
    'typed rounded Whish offer preserves full quoted base economics',
    () async {
      final sale = await coarseSale();
      expect(sale.totalAmount, 2.01);
      expect(sale.paidAmount, 2.01);
      expect(sale.dueAmount, 0);
      final tender = (await orders.getTenders(sale.id)).single;
      expect(tender.currencyCode, 'EUR');
      expect(tender.amount, 0.6);
      expect(tender.amountInBase, 2.0);
      expect(
        (await AppDatabase.instance.db.query(
          'products',
          where: 'id=?',
          whereArgs: [product.id],
        )).single['stock_qty'],
        9,
      );
      expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
    },
  );
  for (final failure in [
    'raw net as paid',
    'off-grid physical',
    'changed conversion',
    'unquoted Whish',
    'cash offer',
    'card offer',
  ]) {
    test(
      'coarse offer rejects $failure without another economic effect',
      () async {
        await coarseSale(key: 'baseline-quote');
        if (failure == 'unquoted Whish') {
          await AppDatabase.instance.db.insert(
            'currencies',
            coarseOffer(
              'whish',
            ).currencies.singleWhere((c) => c.code == 'EUR').toMap(),
          );
        }
        final before = await economicRows();
        await expectLater(
          coarseSale(
            key: 'invalid-new-quote',
            paid: failure == 'raw net as paid' ? 2 : 2.01,
            original: failure == 'off-grid physical' ? 0.605 : 0.6,
            converted: failure == 'changed conversion' ? 2.01 : 2,
            attachOffer: failure != 'unquoted Whish',
            method:
                failure == 'cash offer'
                    ? 'cash'
                    : failure == 'card offer'
                    ? 'card'
                    : 'whish',
          ),
          throwsArgumentError,
        );
        expect(await economicRows(), before);
      },
    );
  }
}
