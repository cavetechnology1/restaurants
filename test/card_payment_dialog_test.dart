import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/models/offered_payment_snapshot.dart';
import 'package:cave_restaurants/core/services/currency_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/features/sales/card_payment_dialog.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Attempt {
  final observed = <CardPaymentResult>[];
  final sales = <OrderEntity>[];
  final errors = <Object>[];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform priorPaths;
  late ProductEntity product;
  late int actor;
  Future<void> prepare({
    double price = 1,
    int places = 2,
    double rate = 3,
  }) async {
    root = await Directory.systemTemp.createTemp('fictional-card-entry-');
    priorPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    await db.update('shop_profile', {
      'base_currency': 'USD',
      'track_stock': 1,
    }, where: 'id=1');
    await db.update('currencies', {
      'decimal_places': places,
      'rate_to_base': 1,
    }, where: "code='USD'");
    await db.insert('currencies', {
      'code': 'EUR',
      'name': 'Fictional euro',
      'symbol': 'E',
      'decimal_places': 2,
      'rate_to_base': rate,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    actor = (await db.query('users', limit: 1)).single['id'] as int;
    final id = await db.insert('products', {
      'name': 'Fictional card item',
      'sku': 'CARD-ONLY',
      'barcode': 'CARD-ONLY',
      'currency_code': 'USD',
      'sell_price': price,
      'cost_price': 0,
      'stock_qty': 10,
    });
    product = ProductEntity.fromMap(
      (await db.query('products', where: 'id=?', whereArgs: [id])).single,
    );
  }

  Future<_Attempt> open(
    WidgetTester tester, {
    String language = 'en',
    String currency = 'EUR',
  }) async {
    final attempt = _Attempt();
    final currencies =
        (await tester.runAsync(() => CurrencyService().listCurrencies()))!;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: Builder(
            builder:
                (context) => ElevatedButton(
                  child: const Text('open'),
                  onPressed: () async {
                    final observed = await showCardPaymentDialog(
                      context: context,
                      totalInBase: product.sellPrice,
                      baseCurrency: 'USD',
                      paymentCurrency: currency,
                      currencies: currencies,
                    );
                    if (observed == null) return;
                    attempt.observed.add(observed);
                    try {
                      // The ordinary production caller preserves its no-tender-row policy.
                      attempt.sales.add(
                        await OrderService().createOrder(
                          items: [
                            CartItem(
                              product: product,
                              qty: 1,
                              unitPrice: product.sellPrice,
                            ),
                          ],
                          userId: actor,
                          discountAmount: 0,
                          taxAmount: 0,
                          paidAmount: observed.paidAmountInBase,
                          paymentMethod: 'card',
                          currencyCode: 'USD',
                          exchangeRate: 1,
                        ),
                      );
                    } catch (error) {
                      attempt.errors.add(error);
                    }
                  },
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return attempt;
  }

  Finder confirm(WidgetTester tester) {
    final t = AppLocalizations.of(tester.element(find.byType(AlertDialog)));
    return find.widgetWithText(FilledButton, t.tr('confirm'));
  }

  Future<void> save(WidgetTester tester, _Attempt attempt) async {
    final button = confirm(tester);
    await tester.runAsync(() async {
      await tester.tap(button);
      for (
        var i = 0;
        i < 500 && attempt.sales.isEmpty && attempt.errors.isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(attempt.errors, isEmpty);
    expect(attempt.sales, hasLength(1));
    expect(tester.takeException(), isNull);
  }

  Future<num> stock(WidgetTester tester) async =>
      (await tester.runAsync(
            () => AppDatabase.instance.db.query(
              'products',
              where: 'id=?',
              whereArgs: [product.id],
            ),
          ))!.single['stock_qty']
          as num;
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await AppDatabase.instance.close();
      PathProviderPlatform.instance = priorPaths;
      await root.delete(recursive: true);
    });
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      'production $language card dialog records EUR1 at rate3 as canonical USD.33 through real OrderService',
      (tester) async {
        await tester.runAsync(() => prepare());
        try {
          final attempt = await open(tester, language: language);
          final t = AppLocalizations.of(
            tester.element(find.byType(AlertDialog)),
          );
          expect(find.text(t.tr('cardPaymentRecordTitle')), findsOneWidget);
          await tester.enterText(find.byType(TextField), '1');
          await tester.pumpAndSettle();
          await save(tester, attempt);
          final result = attempt.observed.single, sale = attempt.sales.single;
          expect(result.originalAmount, 1);
          expect(result.amountInBase, closeTo(1 / 3, 1e-15));
          expect(result.paidAmountInBase, .33);
          expect(sale.currencyCode, 'USD');
          expect(sale.currencyDecimalPlaces, 2);
          expect(sale.totalAmount, 1);
          expect(sale.paidAmount, .33);
          expect(sale.dueAmount, .67);
          expect(await stock(tester), 9);
          expect(
            await tester.runAsync(
              () => AppDatabase.instance.db.query('order_tenders'),
            ),
            isEmpty,
          );
        } finally {
          await finish(tester);
        }
      },
    );
  }
  testWidgets(
    'new physical card representation noise is canonical before conversion and real persistence',
    (tester) async {
      await tester.runAsync(() => prepare());
      try {
        final attempt = await open(tester);
        await tester.enterText(find.byType(TextField), '0.30000000000000004');
        await tester.pumpAndSettle();
        await save(tester, attempt);
        final result = attempt.observed.single;
        expect(result.originalAmount, .3);
        expect(result.amountInBase, .3 / 3);
        expect(result.paidAmountInBase, .1);
        expect(attempt.sales.single.paidAmount, .1);
        expect(attempt.sales.single.dueAmount, .9);
        expect(await stock(tester), 9);
        // The managed caller retains its exact frozen offer contract.
        final offer = OfferedPaymentSnapshot(
          baseCurrency: 'USD',
          displayCurrency: 'EUR',
          method: 'card',
          totalBase: 1,
          currencies:
              (await tester.runAsync(
                () => CurrencyService().listCurrencies(),
              ))!,
        );
        final rows = [
          OrderTenderEntity(
            id: 0,
            orderId: 0,
            kind: 'tender',
            currencyCode: 'EUR',
            amount: result.originalAmount,
            amountInBase: result.amountInBase,
          ),
        ];
        offer.validateSettlement(rows, result.paidAmountInBase);
        expect(offer.settlementPaid(rows), result.paidAmountInBase);
      } finally {
        await finish(tester);
      }
    },
  );
  testWidgets(
    'bad physical card input and a captured valid callback cannot create economic rows',
    (tester) async {
      await tester.runAsync(() => prepare(price: 4.5));
      try {
        final attempt = await open(tester, currency: 'USD');
        final oldCallback =
            tester.widget<FilledButton>(confirm(tester)).onPressed!;
        for (final input in ['4.505', 'abc', 'NaN', 'Infinity', '-1', '']) {
          await tester.enterText(find.byType(TextField), input);
          oldCallback();
          await tester.pumpAndSettle();
          expect(
            tester.widget<FilledButton>(confirm(tester)).onPressed,
            isNull,
          );
          expect(attempt.observed, isEmpty);
          expect(attempt.sales, isEmpty);
          expect(
            await tester.runAsync(
              () => AppDatabase.instance.db.query('orders'),
            ),
            isEmpty,
          );
          expect(await stock(tester), 10);
          expect(tester.takeException(), isNull);
        }
        await tester.enterText(find.byType(TextField), '4.50');
        await tester.pumpAndSettle();
        await save(tester, attempt);
        expect(attempt.sales.single.paidAmount, 4.5);
        expect(await stock(tester), 9);
      } finally {
        await finish(tester);
      }
    },
  );
  testWidgets(
    'ordinary confirmed card overpayment retains the existing business policy',
    (tester) async {
      await tester.runAsync(() => prepare(price: 4.5));
      try {
        final attempt = await open(tester, currency: 'USD');
        await tester.enterText(find.byType(TextField), '5');
        await tester.pumpAndSettle();
        await save(tester, attempt);
        expect(attempt.sales.single.paidAmount, 5);
        expect(attempt.sales.single.dueAmount, 0);
        expect(
          await tester.runAsync(
            () => AppDatabase.instance.db.query('order_tenders'),
          ),
          isEmpty,
        );
      } finally {
        await finish(tester);
      }
    },
  );
  for (final places in [0, 3, 4]) {
    testWidgets(
      'actual configured base precision$places controls card admission and persistence',
      (tester) async {
        await tester.runAsync(() => prepare(places: places));
        try {
          final attempt = await open(tester, currency: 'USD');
          final valid =
              places == 0
                  ? '2'
                  : places == 3
                  ? '1.001'
                  : '1.0001';
          final invalid =
              places == 0
                  ? '1.1'
                  : places == 3
                  ? '1.0001'
                  : '1.00001';
          await tester.enterText(find.byType(TextField), invalid);
          await tester.pumpAndSettle();
          expect(
            tester.widget<FilledButton>(confirm(tester)).onPressed,
            isNull,
          );
          expect(attempt.observed, isEmpty);
          await tester.enterText(find.byType(TextField), valid);
          await tester.pumpAndSettle();
          await save(tester, attempt);
          expect(attempt.sales.single.currencyDecimalPlaces, places);
          expect(attempt.sales.single.paidAmount, double.parse(valid));
        } finally {
          await finish(tester);
        }
      },
    );
  }
  for (final rate in [1e-12, 1e-320]) {
    testWidgets(
      'finite original card input cannot emit an unrepresentable base result at rate$rate',
      (tester) async {
        await tester.runAsync(() => prepare(rate: rate));
        try {
          final attempt = await open(tester);
          await tester.enterText(find.byType(TextField), '1');
          await tester.pumpAndSettle();
          expect(
            tester.widget<FilledButton>(confirm(tester)).onPressed,
            isNull,
          );
          expect(attempt.observed, isEmpty);
          expect(
            await tester.runAsync(
              () => AppDatabase.instance.db.query('orders'),
            ),
            isEmpty,
          );
          expect(await stock(tester), 10);
          expect(tester.takeException(), isNull);
        } finally {
          await finish(tester);
        }
      },
    );
  }
}
