import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/utils/recorded_money_aggregation.dart';

RecordedMoneySource source(
  double value, {
  String code = 'USD',
  Object? places = 2,
  bool sale = true,
  bool qualified = true,
}) => RecordedMoneySource(
  currencyCode: code,
  precision: places,
  isSale: sale,
  qualified: qualified,
  amounts: {'revenue': value},
);
void main() {
  test('exact recorded units remain separate without catalogue formatting', () {
    final g = aggregateRecordedMoney([
      source(1.001, code: 'JOD', places: 3),
      source(10.25),
    ]);
    expect(g.map((x) => x.currencyCode), ['JOD', 'USD']);
    expect(g.map((x) => x.revenue), ['1.001', '10.25']);
  });
  for (final invalid in <Object?>[null, -1, 5, 2.0, '2']) {
    for (final reverse in [false, true]) {
      test(
        'invalid precision $invalid ${invalid.runtimeType} rejects any row order=$reverse',
        () {
          final rows = [source(1), source(1, places: invalid)];
          final g =
              aggregateRecordedMoney(reverse ? rows.reversed : rows).single;
          expect(g.available, false);
          expect(g.revenue, isNull);
          expect(g.unavailableCount, 2);
        },
      );
    }
  }
  test(
    'different valid precision conflicts instead of inventing a common scale',
    () {
      expect(
        aggregateRecordedMoney([
          source(1),
          source(1, places: 3),
        ]).single.available,
        false,
      );
    },
  );
  for (final value in [.001, -.001, 1e-20, double.nan, double.infinity, 1e16]) {
    test('unsafe source $value stays unavailable', () {
      final g = aggregateRecordedMoney([source(1), source(value)]).single;
      expect(g.revenue, isNull);
      expect(g.entryCount, 2);
    });
  }
  test('binary noise exact signed cancellation and genuine zero', () {
    final g =
        aggregateRecordedMoney([
          source(.1 + .2),
          source(-.3, sale: false),
        ]).single;
    expect(g.revenue, '0.00');
    expect(g.saleCount, 1);
    expect(g.returnCount, 1);
    expect(g.available, true);
  });
  test('true subminor fractions cannot cancel into a qualified zero', () {
    expect(
      aggregateRecordedMoney([
        source(.001),
        source(-.001, sale: false),
      ]).single.revenue,
      isNull,
    );
  });
  test('aggregate overflow is unavailable not dropped or rounded', () {
    final g =
        aggregateRecordedMoney(
          List.generate(10000, (_) => source(1e10)),
        ).single;
    expect(g.available, false);
    expect(g.unavailableCount, 10000);
  });
  test(
    'BigInt cancellation is exact even with oversized intermediate sums',
    () {
      final rows = [
        ...List.generate(10000, (_) => source(1e10)),
        ...List.generate(10000, (_) => source(-1e10, sale: false)),
        source(.1),
        source(.2),
      ];
      expect(aggregateRecordedMoney(rows).single.revenue, '0.30');
    },
  );
  test(
    'blank units never get a monetary aggregate; codes are not normalized',
    () {
      final g = aggregateRecordedMoney([
        source(1, code: ''),
        source(1, code: ' '),
        source(1, code: 'usd'),
        source(1, code: 'USD'),
      ]);
      expect(g.length, 4);
      expect(
        g
            .where((x) => x.currencyCode.trim().isEmpty)
            .every((x) => !x.available),
        true,
      );
    },
  );
  test('unqualified or missing fields cannot silently become zero', () {
    expect(
      aggregateRecordedMoney([
        source(1),
        source(1, qualified: false),
      ]).single.available,
      false,
    );
    final g =
        aggregateRecordedMoney([
          source(1),
          RecordedMoneySource(
            currencyCode: 'USD',
            precision: 2,
            amounts: {'paid': 1},
          ),
        ]).single;
    expect(g.revenue, isNull);
  });
}
