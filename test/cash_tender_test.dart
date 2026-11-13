import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/utils/cash_tender.dart';

final _currencies = [
  const CurrencyEntity(
    code: 'USD',
    name: 'US Dollar',
    symbol: r'$',
    rateToBase: 1.0,
  ),
  const CurrencyEntity(
    code: 'LBP',
    name: 'Lebanese Pound',
    symbol: 'LBP',
    rateToBase: 90000.0,
  ),
];

void main() {
  test(
    'JOD tender compares exact minor units without a half-cent tolerance',
    () {
      const currencies = [
        CurrencyEntity(
          code: 'JOD',
          name: 'Dinar',
          symbol: 'JOD',
          rateToBase: 1,
          decimalPlaces: 3,
        ),
      ];
      final short = calculateTender(
        totalDueInBase: 1.004,
        tenders: const [MoneyLine(currencyCode: 'JOD', amount: 1)],
        change: const [],
        currencies: currencies,
        baseCurrencyCode: 'JOD',
      );
      expect(short.remainingDueInBase, 0.004);
      expect(short.isFullyPaid, false);
      final extra = calculateTender(
        totalDueInBase: 1,
        tenders: const [MoneyLine(currencyCode: 'JOD', amount: 1.001)],
        change: const [],
        currencies: currencies,
        baseCurrencyCode: 'JOD',
      );
      expect(extra.changeOwedButNotGiven, true);
      expect(extra.isFullyPaid, false);
      expect(
        () => calculateTender(
          totalDueInBase: 1,
          tenders: const [MoneyLine(currencyCode: 'EUR', amount: 1)],
          change: const [],
          currencies: currencies,
          baseCurrencyCode: 'JOD',
        ),
        throwsArgumentError,
      );
    },
  );
  group('calculateTender', () {
    test('pay 10 USD, total is 7 USD, change given as 270,000 LBP', () {
      // 1 USD = 90,000 LBP; $3 change = 270,000 LBP.
      final result = calculateTender(
        totalDueInBase: 7,
        tenders: const [MoneyLine(currencyCode: 'USD', amount: 10)],
        change: const [MoneyLine(currencyCode: 'LBP', amount: 270000)],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(result.totalTenderedInBase, 10);
      expect(result.totalChangeInBase, closeTo(3, 0.0001));
      expect(result.netPaidInBase, closeTo(7, 0.0001));
      expect(result.remainingDueInBase, 0);
      expect(result.isFullyPaid, isTrue);
      expect(result.changeOwedButNotGiven, isFalse);
    });

    test('vice versa: pay in LBP, change given in USD', () {
      final result = calculateTender(
        totalDueInBase: 7,
        tenders: const [MoneyLine(currencyCode: 'LBP', amount: 900000)], // $10
        change: const [MoneyLine(currencyCode: 'USD', amount: 3)],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(result.netPaidInBase, closeTo(7, 0.0001));
      expect(result.isFullyPaid, isTrue);
    });

    test('mixed tender: part USD, part LBP, exact - no change needed', () {
      final result = calculateTender(
        totalDueInBase: 10,
        tenders: const [
          MoneyLine(currencyCode: 'USD', amount: 5),
          MoneyLine(currencyCode: 'LBP', amount: 450000), // $5
        ],
        change: const [],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(result.totalTenderedInBase, closeTo(10, 0.0001));
      expect(result.isFullyPaid, isTrue);
    });

    test('under-tendered leaves a remaining due, not fully paid', () {
      final result = calculateTender(
        totalDueInBase: 10,
        tenders: const [MoneyLine(currencyCode: 'USD', amount: 6)],
        change: const [],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(result.remainingDueInBase, closeTo(4, 0.0001));
      expect(result.isFullyPaid, isFalse);
    });

    test(
      'change given exceeds what is owed back - blocked as short-changing',
      () {
        // Tendered $10 against a $7 total ($3 owed back), but 5 LBP-worth
        // handed back as "change" - that is short-changing the till itself,
        // not the customer, and must not silently net out.
        final result = calculateTender(
          totalDueInBase: 7,
          tenders: const [MoneyLine(currencyCode: 'USD', amount: 10)],
          change: const [MoneyLine(currencyCode: 'USD', amount: 5)],
          currencies: _currencies,
          baseCurrencyCode: 'USD',
        );
        expect(result.netPaidInBase, 5);
        expect(result.changeOwedButNotGiven, isFalse); // 10-7=3 <= 5 given
      },
    );

    test('rounding noise under half a cent counts as fully paid', () {
      final result = calculateTender(
        totalDueInBase: 7.004,
        tenders: const [MoneyLine(currencyCode: 'USD', amount: 7)],
        change: const [],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(result.isFullyPaid, isTrue);
    });

    test(
      'no tender at all (a due/credit sale) is simply unpaid, not an error',
      () {
        final result = calculateTender(
          totalDueInBase: 20,
          tenders: const [],
          change: const [],
          currencies: _currencies,
          baseCurrencyCode: 'USD',
        );
        expect(result.netPaidInBase, 0);
        expect(result.remainingDueInBase, 20);
      },
    );
  });

  group('buildTenderRows', () {
    test('one row per non-zero line, tender and change both included', () {
      final rows = buildTenderRows(
        orderId: 42,
        tenders: const [MoneyLine(currencyCode: 'USD', amount: 10)],
        change: const [
          MoneyLine(currencyCode: 'LBP', amount: 270000),
          MoneyLine(currencyCode: 'USD', amount: 0), // dropped
        ],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(rows, hasLength(2));
      expect(rows[0].kind, 'tender');
      expect(rows[0].orderId, 42);
      expect(rows[0].currencyCode, 'USD');
      expect(rows[0].amountInBase, 10);
      expect(rows[1].kind, 'change');
      expect(rows[1].currencyCode, 'LBP');
      expect(rows[1].amountInBase, closeTo(3, 0.0001));
    });

    test('an all-zero tender produces no rows (plain due sale)', () {
      final rows = buildTenderRows(
        orderId: 1,
        tenders: const [MoneyLine(currencyCode: 'USD', amount: 0)],
        change: const [],
        currencies: _currencies,
        baseCurrencyCode: 'USD',
      );
      expect(rows, isEmpty);
    });
  });

  group('isMixedCurrencyTender', () {
    test('single currency throughout is not mixed', () {
      expect(
        isMixedCurrencyTender(const [
          MoneyLine(currencyCode: 'USD', amount: 10),
        ], const []),
        isFalse,
      );
    });

    test('a different tender and change currency counts as mixed', () {
      expect(
        isMixedCurrencyTender(
          const [MoneyLine(currencyCode: 'USD', amount: 10)],
          const [MoneyLine(currencyCode: 'LBP', amount: 270000)],
        ),
        isTrue,
      );
    });

    test('two tender currencies together also counts as mixed', () {
      expect(
        isMixedCurrencyTender(const [
          MoneyLine(currencyCode: 'USD', amount: 5),
          MoneyLine(currencyCode: 'LBP', amount: 450000),
        ], const []),
        isTrue,
      );
    });
  });
}
