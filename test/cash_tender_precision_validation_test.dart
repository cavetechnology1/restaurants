import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/utils/cash_tender.dart';
import 'package:cave_restaurants/features/sales/cash_tender_dialog.dart';

const usd = CurrencyEntity(
  code: 'USD',
  name: 'Dollar',
  symbol: r'$',
  rateToBase: 1,
);
const lbp = CurrencyEntity(
  code: 'LBP',
  name: 'Pound',
  symbol: 'LBP',
  rateToBase: 90000,
  decimalPlaces: 0,
);

Future<List<CashTenderResult>> openTender(
  WidgetTester tester, {
  String language = 'en',
  double total = 4.5,
  String base = 'USD',
  String? defaultCurrency,
  List<CurrencyEntity> currencies = const [usd, lbp],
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
                    baseCurrency: base,
                    defaultCurrency: defaultCurrency ?? base,
                    currencies: currencies,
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

void main() {
  for (final invalid in [4.505, -1.0, double.nan, double.infinity]) {
    test(
      'new USD physical amount $invalid is rejected by both calculation and row construction',
      () {
        final lines = [MoneyLine(currencyCode: 'USD', amount: invalid)];
        expect(
          () => calculateTender(
            totalDueInBase: 4.5,
            tenders: lines,
            change: const [],
            currencies: const [usd],
            baseCurrencyCode: 'USD',
          ),
          throwsArgumentError,
        );
        expect(
          () => buildTenderRows(
            orderId: 1,
            tenders: lines,
            change: const [],
            currencies: const [usd],
            baseCurrencyCode: 'USD',
          ),
          throwsArgumentError,
        );
        expect(
          () => buildTenderRows(
            orderId: 1,
            tenders: const [],
            change: lines,
            currencies: const [usd],
            baseCurrencyCode: 'USD',
          ),
          throwsArgumentError,
        );
      },
    );
  }
  test(
    'explicit currency grids and binary representation noise remain distinct',
    () {
      expect(fitsCashAmount(4.505, 2), false);
      expect(fitsCashAmount(4.505, 3), true);
      expect(fitsCashAmount(.0001, 4), true);
      expect(fitsCashAmount(.1, 0), false);
      expect(fitsCashAmount(0.30000000000000004, 2), true);
      expect(fitsCashAmount(1, -1), false);
      expect(fitsCashAmount(1, 5), false);
      expect(
        () => calculateTender(
          totalDueInBase: 1,
          tenders: const [MoneyLine(currencyCode: 'USD', amount: 1)],
          change: const [],
          currencies: const [],
          baseCurrencyCode: 'USD',
        ),
        throwsArgumentError,
      );
    },
  );
  test(
    'three foreign conversions retain aggregate rounding and raw conversion witnesses',
    () {
      const currencies = [
        usd,
        CurrencyEntity(
          code: 'AAA',
          name: 'A',
          symbol: 'A',
          rateToBase: 3,
          decimalPlaces: 0,
        ),
        CurrencyEntity(
          code: 'BBB',
          name: 'B',
          symbol: 'B',
          rateToBase: 3,
          decimalPlaces: 0,
        ),
        CurrencyEntity(
          code: 'CCC',
          name: 'C',
          symbol: 'C',
          rateToBase: 3,
          decimalPlaces: 0,
        ),
      ];
      const lines = [
        MoneyLine(currencyCode: 'AAA', amount: 1),
        MoneyLine(currencyCode: 'BBB', amount: 1),
        MoneyLine(currencyCode: 'CCC', amount: 1),
      ];
      final calc = calculateTender(
        totalDueInBase: 1,
        tenders: lines,
        change: const [],
        currencies: currencies,
        baseCurrencyCode: 'USD',
      );
      final rows = buildTenderRows(
        orderId: 1,
        tenders: lines,
        change: const [],
        currencies: currencies,
        baseCurrencyCode: 'USD',
      );
      expect(calc.netPaidInBase, 1);
      expect(rows, hasLength(3));
      for (final row in rows) {
        expect(row.amountInBase, closeTo(1 / 3, 1e-15));
      }
      expect(
        rows.fold<double>(0, (sum, row) => sum + row.amountInBase),
        closeTo(1, 1e-15),
      );
    },
  );
  for (final language in ['en', 'ar']) {
    testWidgets(
      'new $language tender rejects malformed and off-grid input before allowing exact cash and change',
      (tester) async {
        final results = await openTender(tester, language: language);
        final t = AppLocalizations.of(tester.element(find.byType(AlertDialog)));
        final confirm = find.widgetWithText(FilledButton, t.tr('confirm'));
        final oldCallback = tester.widget<FilledButton>(confirm).onPressed!;
        for (final input in ['4.505', 'abc', 'NaN', 'Infinity', '-1', '.']) {
          await tester.enterText(find.byType(TextField).first, input);
          // A callback captured while valid must re-read the current entered text.
          oldCallback();
          await tester.pumpAndSettle();
          expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
          expect(
            find.text(
              t
                  .tr('cashTenderAmountInvalid')
                  .replaceAll('{currency}', 'USD')
                  .replaceAll('{places}', '2'),
            ),
            findsOneWidget,
          );
          expect(results, isEmpty);
          expect(tester.takeException(), isNull);
        }
        await tester.enterText(find.byType(TextField).first, '5');
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(results, hasLength(1));
        expect(results.single.paidAmountInBase, 4.5);
        expect(results.single.tenders.single.amount, 5);
        expect(results.single.change.single.amount, .5);
      },
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
    );
  }
  for (final places in [3, 4]) {
    testWidgets('$places-place currency returns a real minor unit of change', (
      tester,
    ) async {
      final currency = CurrencyEntity(
        code: places == 3 ? 'JOD' : 'TST',
        name: 'Fictional currency',
        symbol: 'F',
        rateToBase: 1,
        decimalPlaces: places,
      );
      final results = await openTender(
        tester,
        total: 1,
        base: currency.code,
        currencies: [currency],
      );
      final text = places == 3 ? '1.001' : '1.0001';
      await tester.enterText(find.byType(TextField).first, text);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 1);
      expect(results.single.change.single.amount, places == 3 ? .001 : .0001);
    });
  }
  testWidgets(
    'zero-place physical currency rejects fractions and preserves deliberate partial cash',
    (tester) async {
      const currency = CurrencyEntity(
        code: 'LBP',
        name: 'Pound',
        symbol: 'LBP',
        rateToBase: 1,
        decimalPlaces: 0,
      );
      final results = await openTender(
        tester,
        total: 10,
        base: 'LBP',
        currencies: [currency],
      );
      await tester.enterText(find.byType(TextField).first, '5.5');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Confirm'))
            .onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField).first, '5');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 5);
      expect(results.single.change, isEmpty);
    },
  );
  testWidgets(
    'changing the selected currency revalidates the same entered digits',
    (tester) async {
      const dinar = CurrencyEntity(
        code: 'JOD',
        name: 'Dinar',
        symbol: 'JOD',
        rateToBase: 1,
        decimalPlaces: 3,
      );
      final results = await openTender(
        tester,
        total: 1,
        base: 'JOD',
        currencies: [dinar, usd],
      );
      await tester.enterText(find.byType(TextField).first, '1.001');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('USD').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Confirm'))
            .onPressed,
        isNull,
      );
      expect(results, isEmpty);
      await tester.enterText(find.byType(TextField).first, '1.00');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.tenders.single.currencyCode, 'USD');
      expect(results.single.paidAmountInBase, 1);
    },
  );
  testWidgets(
    'prefilled tender is selected on focus so ordinary typing replaces it',
    (tester) async {
      final results = await openTender(tester);
      final controller =
          tester.widget<TextField>(find.byType(TextField).first).controller!;
      expect(
        controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 4),
      );
      final entered = controller.text.replaceRange(
        controller.selection.start,
        controller.selection.end,
        '5',
      );
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: entered,
          selection: TextSelection.collapsed(offset: entered.length),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.text, '5');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 4.5);
      expect(results.single.change.single.amount, .5);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
  for (final context in [
    (
      name: 'missing selected currency',
      base: 'USD',
      selected: 'EUR',
      currencies: <CurrencyEntity>[usd],
    ),
    (
      name: 'duplicate currency',
      base: 'USD',
      selected: 'USD',
      currencies: <CurrencyEntity>[usd, usd],
    ),
    (
      name: 'missing base currency',
      base: 'MISSING',
      selected: 'USD',
      currencies: <CurrencyEntity>[usd],
    ),
    (
      name: 'invalid precision',
      base: 'USD',
      selected: 'USD',
      currencies: <CurrencyEntity>[
        CurrencyEntity(
          code: 'USD',
          name: 'Dollar',
          symbol: r'$',
          rateToBase: 1,
          decimalPlaces: 5,
        ),
      ],
    ),
    (
      name: 'invalid rate',
      base: 'USD',
      selected: 'USD',
      currencies: <CurrencyEntity>[
        CurrencyEntity(
          code: 'USD',
          name: 'Dollar',
          symbol: r'$',
          rateToBase: 0,
        ),
      ],
    ),
  ]) {
    testWidgets(
      '${context.name} gives a disabled error without a dropdown assertion or fallback',
      (tester) async {
        final results = await openTender(
          tester,
          base: context.base,
          defaultCurrency: context.selected,
          currencies: context.currencies,
        );
        expect(tester.takeException(), isNull);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Confirm'),
              )
              .onPressed,
          isNull,
        );
        final t = AppLocalizations.of(tester.element(find.byType(AlertDialog)));
        expect(find.text(t.tr('cashTenderCurrencyUnavailable')), findsWidgets);
        expect(results, isEmpty);
      },
    );
  }
  testWidgets(
    'inexact change currency stays reviewable and cannot silently create a partial sale',
    (tester) async {
      const whole = CurrencyEntity(
        code: 'BIG',
        name: 'Whole unit',
        symbol: 'BIG',
        rateToBase: 1,
        decimalPlaces: 0,
      );
      final results = await openTender(
        tester,
        total: .5,
        currencies: [usd, whole],
      );
      await tester.enterText(find.byType(TextField).first, '1');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButton<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('BIG').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Confirm'))
            .onPressed,
        isNull,
      );
      expect(results, isEmpty);
      await tester.tap(find.byType(DropdownButton<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('USD').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, .5);
      expect(results.single.change.single.amount, .5);
    },
  );
  testWidgets(
    'binary representation noise remains a valid two-place cash amount',
    (tester) async {
      final results = await openTender(tester, total: .3);
      await tester.enterText(
        find.byType(TextField).first,
        '0.30000000000000004',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, .3);
      expect(results.single.change, isEmpty);
    },
  );
  testWidgets(
    'current USD metadata may explicitly use three places without a preset override',
    (tester) async {
      const configured = CurrencyEntity(
        code: 'USD',
        name: 'Configured dollar',
        symbol: r'$',
        rateToBase: 1,
        decimalPlaces: 3,
      );
      final results = await openTender(
        tester,
        total: 1,
        currencies: [configured],
      );
      await tester.enterText(find.byType(TextField).first, '1.001');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 1);
      expect(results.single.change.single.amount, .001);
    },
  );
  testWidgets(
    'an empty unused extra currency remains a zero field and never persists a tender row',
    (tester) async {
      final results = await openTender(tester);
      final t = AppLocalizations.of(tester.element(find.byType(AlertDialog)));
      await tester.tap(find.text(t.tr('addAnotherCurrency')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(results.single.paidAmountInBase, 4.5);
      final rows = buildTenderRows(
        orderId: 1,
        tenders: results.single.tenders,
        change: results.single.change,
        currencies: const [usd, lbp],
        baseCurrencyCode: 'USD',
      );
      expect(rows, hasLength(1));
      expect(rows.single.currencyCode, 'USD');
      expect(rows.single.amount, 4.5);
    },
  );
}
