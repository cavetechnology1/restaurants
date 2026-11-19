import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/sales/cash_tender_dialog.dart';

const usd = CurrencyEntity(
  code: 'USD',
  name: 'Dollar',
  symbol: r'$',
  rateToBase: 1,
  decimalPlaces: 2,
);
const eur = CurrencyEntity(
  code: 'EUR',
  name: 'Euro',
  symbol: '€',
  rateToBase: 3,
  decimalPlaces: 2,
);

Future<List<CashTenderResult>> openCash(
  WidgetTester tester, {
  String language = 'en',
  double total = 1,
  String selected = 'EUR',
  List<CurrencyEntity> active = const [eur],
  CurrencyEntity? base = usd,
}) async {
  final results = <CashTenderResult>[];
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
                onPressed: () async {
                  final result = await showCashTenderDialog(
                    context: context,
                    totalInBase: total,
                    baseCurrency: 'USD',
                    defaultCurrency: selected,
                    currencies: active,
                    baseCurrencyDefinition: base,
                  );
                  if (result != null) results.add(result);
                },
                child: const Text('open'),
              ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return results;
}

Finder confirm(WidgetTester tester) {
  final t = AppLocalizations.of(tester.element(find.byType(AlertDialog)));
  return find.widgetWithText(FilledButton, t.tr('confirm'));
}

void onlyActiveEuro(WidgetTester tester) {
  final pickers = tester.widgetList<DropdownButton<String>>(
    find.byType(DropdownButton<String>),
  );
  expect(pickers, isNotEmpty);
  for (final picker in pickers) {
    expect(picker.items!.map((item) => item.value), ['EUR']);
  }
}

void main() {
  for (final language in ['en', 'ar']) {
    testWidgets(
      'inactive base computes exact cash with active-only $language choices',
      (tester) async {
        final results = await openCash(tester, language: language);
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, '3.00');
        onlyActiveEuro(tester);
        expect(tester.takeException(), isNull);
        await tester.tap(confirm(tester));
        await tester.pumpAndSettle();
        expect(results, hasLength(1));
        expect(results.single.paidAmountInBase, 1);
        expect(results.single.tenders.single.currencyCode, 'EUR');
        expect(results.single.tenders.single.amount, 3);
        expect(results.single.change, isEmpty);
      },
    );
  }

  testWidgets(
    'inactive base supports exact active-currency change without offering base',
    (tester) async {
      final results = await openCash(tester);
      await tester.enterText(find.byType(TextField), '3.03');
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButton<String>), findsNWidgets(2));
      onlyActiveEuro(tester);
      await tester.tap(confirm(tester));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 1);
      expect(results.single.tenders.single.amount, 3.03);
      expect(results.single.change.single.currencyCode, 'EUR');
      expect(results.single.change.single.amount, .03);
    },
  );

  const invalidDefinitions = <CurrencyEntity?>[
    null,
    CurrencyEntity(
      code: 'JPY',
      name: 'Wrong base',
      symbol: 'J',
      rateToBase: 1,
      decimalPlaces: 0,
    ),
    CurrencyEntity(
      code: 'USD',
      name: 'Bad rate',
      symbol: r'$',
      rateToBase: 0,
      decimalPlaces: 2,
    ),
    CurrencyEntity(
      code: 'USD',
      name: 'Bad precision',
      symbol: r'$',
      rateToBase: 1,
      decimalPlaces: 5,
    ),
  ];
  for (var index = 0; index < invalidDefinitions.length; index++) {
    testWidgets(
      'missing or invalid explicit inactive base $index stays blocked',
      (tester) async {
        final results = await openCash(tester, base: invalidDefinitions[index]);
        expect(tester.takeException(), isNull);
        expect(tester.widget<FilledButton>(confirm(tester)).onPressed, isNull);
        onlyActiveEuro(tester);
        final t = AppLocalizations.of(tester.element(find.byType(AlertDialog)));
        expect(find.text(t.tr('cashTenderCurrencyUnavailable')), findsWidgets);
        expect(results, isEmpty);
      },
    );
  }

  testWidgets(
    'explicit calculation base cannot become an inactive physical tender',
    (tester) async {
      final results = await openCash(tester, selected: 'USD');
      onlyActiveEuro(tester);
      expect(tester.takeException(), isNull);
      expect(tester.widget<FilledButton>(confirm(tester)).onPressed, isNull);
      expect(results, isEmpty);
    },
  );

  testWidgets(
    'inactive base context does not hide duplicate active definitions',
    (tester) async {
      final results = await openCash(tester, active: const [eur, eur]);
      onlyActiveEuro(tester);
      expect(tester.takeException(), isNull);
      expect(tester.widget<FilledButton>(confirm(tester)).onPressed, isNull);
      expect(results, isEmpty);
    },
  );

  testWidgets('explicit base never overrides an already active currency grid', (
    tester,
  ) async {
    const otherPrecision = CurrencyEntity(
      code: 'USD',
      name: 'Other grid',
      symbol: r'$',
      rateToBase: 1,
      decimalPlaces: 3,
    );
    final results = await openCash(
      tester,
      selected: 'USD',
      active: const [usd, eur],
      base: otherPrecision,
    );
    await tester.enterText(find.byType(TextField), '1.001');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirm(tester)).onPressed, isNull);
    expect(results, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'inactive base uses its explicit precision for display and partial payment',
    (tester) async {
      const threePlaces = CurrencyEntity(
        code: 'USD',
        name: 'Three places',
        symbol: r'$',
        rateToBase: 1,
        decimalPlaces: 3,
      );
      final results = await openCash(tester, total: 1.001, base: threePlaces);
      expect(find.textContaining(r'$1.001'), findsOneWidget);
      onlyActiveEuro(tester);
      await tester.tap(confirm(tester));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 1);
      expect(results.single.change, isEmpty);
    },
  );
}
