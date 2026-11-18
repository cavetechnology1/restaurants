// Pure display-policy tests. No database, providers, platform effects or SDK
// initialization: saved values must not inherit today's editable currency.
import 'package:cave_restaurants/core/utils/saved_money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SavedMoneyPrecision', () {
    for (var places = 0; places <= 4; places++) {
      test('honors valid saved precision $places', () {
        final unit = [1.0, 0.1, 0.01, 0.001, 0.0001][places];
        final policy = SavedMoneyPrecision(places, [unit, -unit, 0]);
        expect(policy.hasPrecision, isTrue);
        expect(policy.hasFiniteAmounts, isTrue);
        expect(policy.unsafePrecision, isFalse);
        expect(policy.usable, isTrue);
        expect(policy.formatNumber(unit), unit.toStringAsFixed(places));
        expect(policy.formatNumber(-unit), (-unit).toStringAsFixed(places));
        expect(policy.formatNumber(0), 0.0.toStringAsFixed(places));
      });
    }

    for (final places in <int?>[null, -1, 5]) {
      test('missing or invalid saved precision $places stays raw', () {
        final policy = SavedMoneyPrecision(places, [1.00001, 0.00001]);
        expect(policy.hasPrecision, isFalse);
        expect(policy.hasFiniteAmounts, isTrue);
        expect(policy.usable, isFalse);
        expect(policy.formatNumber(1.00001), '1.00001');
        expect(policy.formatNumber(0.00001), '0.00001');
      });
    }

    for (final conflict in [0.001, -0.001, 1e-20, -1e-20, 1.005]) {
      test('real off-grid source $conflict makes whole policy raw', () {
        final policy = SavedMoneyPrecision(2, [1, conflict, 0]);
        expect(policy.hasPrecision, isTrue);
        expect(policy.hasFiniteAmounts, isTrue);
        expect(policy.unsafePrecision, isTrue);
        expect(policy.usable, isFalse);
        expect(policy.formatNumber(conflict), conflict.toString());
        expect(policy.formatNumber(1), '1.0');
      });
    }

    test('ordinary 0.10 plus 0.20 binary noise retains two decimals', () {
      final policy = SavedMoneyPrecision(2, [0.1 + 0.2, 0.3, 0]);
      expect(policy.hasFiniteAmounts, isTrue);
      expect(policy.unsafePrecision, isFalse);
      expect(policy.usable, isTrue);
      expect(policy.formatNumber(0.1 + 0.2), '0.30');
    });

    test(
      'computed receipt sums use the whole-source policy, not a new grid check',
      () {
        final source = List<double>.filled(100, 0.1);
        final computed = source.fold<double>(0, (sum, value) => sum + value);
        final policy = SavedMoneyPrecision(2, source);
        expect(
          computed,
          isNot(10.0),
          reason: 'The fixture must expose accumulation noise',
        );
        expect(policy.usable, isTrue);
        expect(policy.formatNumber(computed), '10.00');
      },
    );

    test('legacy computed values remain raw instead of silently rounded', () {
      final policy = SavedMoneyPrecision(null, [0.1, 0.2]);
      expect(policy.formatNumber(0.1 + 0.2), '0.30000000000000004');
    });

    for (final invalid in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      test('nonfinite source $invalid is not usable', () {
        final policy = SavedMoneyPrecision(2, [1, invalid]);
        expect(policy.hasFiniteAmounts, isFalse);
        expect(policy.usable, isFalse);
      });
    }

    for (final unsafe in [1e14, -1e14, 100000000000.001]) {
      test('large or ambiguous source $unsafe preserves raw value', () {
        final policy = SavedMoneyPrecision(2, [unsafe]);
        expect(policy.hasFiniteAmounts, isTrue);
        expect(policy.unsafePrecision, isTrue);
        expect(policy.usable, isFalse);
        expect(policy.formatNumber(unsafe), unsafe.toString());
      });
    }
  });

  group('sumSavedMoney', () {
    test('empty input is unavailable, not a zero total', () {
      expect(sumSavedMoney(const [], 2), isNull);
    });

    for (final places in <int?>[null, -1, 5]) {
      test('invalid precision $places never yields a monetary sum', () {
        expect(sumSavedMoney([1, 2], places), isNull);
      });
    }

    for (var places = 0; places <= 4; places++) {
      test('sums exact minor units at precision $places', () {
        final unit = [1.0, 0.1, 0.01, 0.001, 0.0001][places];
        expect(
          sumSavedMoney([unit, unit], places),
          (unit * 2).toStringAsFixed(places),
        );
        expect(
          sumSavedMoney([-unit, -unit], places),
          (-unit * 2).toStringAsFixed(places),
        );
        expect(
          sumSavedMoney([unit, -unit], places),
          0.0.toStringAsFixed(places),
        );
      });
    }

    test('zero and negative zero are an explicit exact zero', () {
      expect(sumSavedMoney([0, -0.0], 2), '0.00');
    });

    test('decimal addition and accepted source noise do not accumulate', () {
      expect(sumSavedMoney([0.1, 0.2], 2), '0.30');
      expect(sumSavedMoney([0.1 + 0.2, 0.1], 2), '0.40');
      expect(sumSavedMoney(List<double>.filled(100, 0.1), 2), '10.00');
    });

    test(
      'does not silently filter negative inputs as if all sums were owed',
      () {
        expect(sumSavedMoney([10, -2], 2), '8.00');
        // History owns its positive-due policy, after validating every source.
        final due = [0.10, -0.20, 0.20];
        expect(sumSavedMoney(due.where((value) => value > 0), 2), '0.30');
      },
    );

    for (final invalid in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      test('does not skip a nonfinite source $invalid', () {
        expect(sumSavedMoney([1, invalid, 2], 2), isNull);
        expect(sumSavedMoney([invalid, 0], 2), isNull);
      });
    }

    for (final invalid in [
      0.001,
      -0.001,
      1e-20,
      -1e-20,
      1.005,
      1e14,
      -1e14,
      100000000000.001,
    ]) {
      test('does not round or skip unsafe source $invalid', () {
        expect(sumSavedMoney([1, invalid, 2], 2), isNull);
      });
    }

    test('cancelling invalid fractions cannot make source data safe', () {
      expect(sumSavedMoney([0.001, -0.001], 2), isNull);
      expect(sumSavedMoney([1e14, -1e14], 2), isNull);
    });

    test(
      'formats the exact safe integer boundary without converting back to double',
      () {
        // Each input meets the source-grid and relative-noise guards. The sum
        // is exactly 9,007,199,254,740,991 minor units, the allowed upper bound.
        final amounts = [
          ...List<double>.filled(9007, 10000000000),
          1992547409.91,
        ];
        expect(SavedMoneyPrecision(2, amounts).usable, isTrue);
        expect(sumSavedMoney(amounts, 2), '90071992547409.91');
        expect(
          sumSavedMoney(amounts.map((value) => -value), 2),
          '-90071992547409.91',
        );
        expect(sumSavedMoney([...amounts, 0.01], 2), isNull);
        expect(
          sumSavedMoney([...amounts.map((value) => -value), -0.01], 2),
          isNull,
        );
      },
    );

    test('many individually safe sources can overflow the aggregate limit', () {
      final amounts = List<double>.filled(10000, 10000000000);
      expect(SavedMoneyPrecision(2, amounts).usable, isTrue);
      expect(sumSavedMoney(amounts, 2), isNull);
    });

    test(
      'BigInt accumulation permits exact cancellation without order-dependent double overflow',
      () {
        final positive = List<double>.filled(10000, 10000000000);
        final negative = positive.map((value) => -value);
        // Intermediate sums exceed the bound, but remain exact BigInts. The
        // API promises a final range check, not a source-order-dependent result.
        expect(sumSavedMoney([...positive, ...negative, 0.1, 0.2], 2), '0.30');
        expect(sumSavedMoney([0.1, ...negative, 0.2, ...positive], 2), '0.30');
      },
    );
  });
}
