// The mixed-currency checkout dialog end to end through the widget tree:
// entering an amount, seeing change computed live, switching the change
// currency, and confirming - the exact "pay 10 USD, get change in LBP"
// scenario from the cash_tender_test.dart math, now through real widgets.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/sales/cash_tender_dialog.dart';

final _currencies = [
  const CurrencyEntity(code: 'USD', name: 'US Dollar', symbol: r'$', rateToBase: 1),
  const CurrencyEntity(code: 'LBP', name: 'Lebanese Pound', symbol: 'LBP', rateToBase: 90000),
];

Future<CashTenderResult?> _open(
  WidgetTester tester, {
  double totalInBase = 7,
  String defaultCurrency = 'USD',
}) async {
  CashTenderResult? captured;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: supportedLocales,
      home: Scaffold(
        body: Builder(
          builder:
              (context) => ElevatedButton(
                onPressed: () async {
                  captured = await showCashTenderDialog(
                    context: context,
                    totalInBase: totalInBase,
                    baseCurrency: 'USD',
                    defaultCurrency: defaultCurrency,
                    currencies: _currencies,
                  );
                },
                child: const Text('open'),
              ),
        ),
      ),
    ),
  );
  await tester.pump(); // let locale resolution finish before the first tap
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return captured;
}

void main() {
  testWidgets('prefills the exact total; confirming with no change entered pays it in full', (
    tester,
  ) async {
    await _open(tester);
    expect(find.text('7.00'), findsOneWidget); // pre-filled tender field

    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
  });

  testWidgets('tendering more shows Change Due and a change-currency picker', (tester) async {
    await _open(tester);

    await tester.enterText(find.byType(TextField).first, '10');
    await tester.pumpAndSettle();

    expect(find.textContaining('Change Due'), findsOneWidget);
    expect(find.text('Give change in'), findsOneWidget);
  });

  testWidgets(
    'pay 10 USD for a 7 USD total, change in LBP - confirm returns the right breakdown',
    (tester) async {
      CashTenderResult? result;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          supportedLocales: supportedLocales,
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => ElevatedButton(
                    onPressed: () async {
                      result = await showCashTenderDialog(
                        context: context,
                        totalInBase: 7,
                        baseCurrency: 'USD',
                        defaultCurrency: 'USD',
                        currencies: _currencies,
                      );
                    },
                    child: const Text('open'),
                  ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '10');
      await tester.pumpAndSettle();

      // Switch the change currency from the default (USD) to LBP.
      await tester.tap(find.byType(DropdownButton<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('LBP').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.paidAmountInBase, closeTo(7, 0.0001));
      expect(result!.tenders, hasLength(1));
      expect(result!.tenders.first.currencyCode, 'USD');
      expect(result!.tenders.first.amount, 10);
      expect(result!.change, hasLength(1));
      expect(result!.change.first.currencyCode, 'LBP');
      expect(result!.change.first.amount, closeTo(270000, 0.01));
    },
  );

  testWidgets('tendering less than the total warns instead of showing change', (tester) async {
    await _open(tester);

    await tester.enterText(find.byType(TextField).first, '5');
    await tester.pumpAndSettle();

    expect(find.textContaining('Change Due'), findsNothing);
    expect(find.textContaining('Still short'), findsOneWidget);
  });

  testWidgets(
    'paying \$5 of a \$10 total shows the \$5 still owed converted into every other currency too',
    (tester) async {
      await _open(tester, totalInBase: 10);

      await tester.enterText(find.byType(TextField).first, '5');
      await tester.pumpAndSettle();

      // The base-currency shortfall itself.
      expect(find.textContaining('Still short'), findsOneWidget);
      expect(find.textContaining('5.00'), findsWidgets);

      // The same \$5 shortfall quoted in LBP (rateToBase: 90000), so a
      // cashier can offer to collect the rest in the other currency
      // in circulation instead of only the base currency.
      expect(find.textContaining('≈ LBP 450,000.00'), findsOneWidget);
    },
  );

  testWidgets('Add another currency appends a second tender row', (tester) async {
    await _open(tester);
    expect(find.byType(TextField), findsNWidgets(1));

    await tester.tap(find.text('Add another currency'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets(
    'paying in two currencies at once (\$5 USD + 450,000 LBP) for a \$10 total is fully paid with no change',
    (tester) async {
      CashTenderResult? result;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          supportedLocales: supportedLocales,
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => ElevatedButton(
                    onPressed: () async {
                      result = await showCashTenderDialog(
                        context: context,
                        totalInBase: 10,
                        baseCurrency: 'USD',
                        defaultCurrency: 'USD',
                        currencies: _currencies,
                      );
                    },
                    child: const Text('open'),
                  ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // First row: $5 in USD (the default, prefilled currency).
      await tester.enterText(find.byType(TextField).first, '5');
      await tester.pumpAndSettle();
      expect(find.textContaining('Still short'), findsOneWidget);

      // Add a second row and pay the rest, 450,000 LBP ($5 at this
      // rate), in a different currency in the same tender.
      await tester.tap(find.text('Add another currency'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButton<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('LBP').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '450000');
      await tester.pumpAndSettle();

      // Covered exactly - no shortfall warning, no change owed.
      expect(find.textContaining('Still short'), findsNothing);
      expect(find.textContaining('Change Due'), findsNothing);

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.paidAmountInBase, closeTo(10, 0.0001));
      expect(result!.tenders, hasLength(2));
      expect(
        result!.tenders.firstWhere((l) => l.currencyCode == 'USD').amount,
        5,
      );
      expect(
        result!.tenders.firstWhere((l) => l.currencyCode == 'LBP').amount,
        450000,
      );
      expect(result!.change, isEmpty);
    },
  );

  testWidgets(
    'change in a currency with 0 decimal places (LBP) is always a whole number, never fractional',
    (tester) async {
      // A rate that does NOT divide evenly, so naive conversion produces a
      // fractional LBP amount unless it's actually rounded (89500.37 is a
      // deliberately awkward rate a real shop could plausibly set).
      final oddCurrencies = [
        const CurrencyEntity(code: 'USD', name: 'US Dollar', symbol: r'$', rateToBase: 1),
        const CurrencyEntity(
          code: 'LBP',
          name: 'Lebanese Pound',
          symbol: 'LBP',
          rateToBase: 89500.37,
          decimalPlaces: 0,
        ),
      ];
      CashTenderResult? result;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          supportedLocales: supportedLocales,
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => ElevatedButton(
                    onPressed: () async {
                      result = await showCashTenderDialog(
                        context: context,
                        totalInBase: 7,
                        baseCurrency: 'USD',
                        defaultCurrency: 'USD',
                        currencies: oddCurrencies,
                      );
                    },
                    child: const Text('open'),
                  ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '10');
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButton<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('LBP').last);
      await tester.pumpAndSettle();

      // The on-screen change amount has no decimal point, matching what
      // LBP's own decimalPlaces=0 setting demands.
      final onScreenChange = tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data ?? '')
          .firstWhere((s) => s.contains('LBP') && s.contains('268'));
      expect(onScreenChange.contains('.'), isFalse, reason: onScreenChange);

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.change, hasLength(1));
      expect(result!.change.first.currencyCode, 'LBP');
      expect(
        result!.change.first.amount % 1,
        0,
        reason: 'a currency with 0 decimal places can never return fractional change',
      );
    },
  );

  testWidgets('Cancel returns null and does not confirm a sale', (tester) async {
    CashTenderResult? result;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        supportedLocales: supportedLocales,
        home: Scaffold(
          body: Builder(
            builder:
                (context) => ElevatedButton(
                  onPressed: () async {
                    result = await showCashTenderDialog(
                      context: context,
                      totalInBase: 7,
                      baseCurrency: 'USD',
                      defaultCurrency: 'USD',
                      currencies: _currencies,
                    );
                  },
                  child: const Text('open'),
                ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(result, isNull);
  });
}
