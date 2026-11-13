import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/utils/accounting.dart';

void main() {
  VatSale s(
    String d,
    double total, {
    double tax = 0,
    String status = 'completed',
  }) => (
    date: DateTime.parse(d),
    total: total,
    tax: tax,
    status: status,
    currencyCode: 'USD',
    decimalPlaces: 2,
  );

  test('VAT inside VAT-inclusive prices, by month (as the web)', () {
    expect(vatIn(111, 11, decimalPlaces: 2), 11);
    final r = vatSummary([
      s('2026-09-10', 111),
      s('2026-10-02', 222),
      s('2026-10-03', 50, tax: 5),
      s('2026-10-04', 999, status: 'refunded'),
    ], rate: 11);
    expect(r.months.map((m) => m.key), ['2026-09', '2026-10']);
    expect(r.months[1].sales, 272);
    expect(r.months[1].vat, 27);
    expect(r.months[1].net, 245);
    expect(r.total.orders, 3);
    expect(r.total.vat, 38);
  });

  test(
    'VAT provenance counts fallback without changing amounts or credits',
    () {
      final rows = [
        s('2026-09-01', 111),
        s('2026-09-02', -111),
        s('2026-10-01', 50, tax: 5),
        s('2026-10-02', -50, tax: -5, status: 'return_credit'),
        s('2026-10-03', -10, status: 'return_credit'),
        s('2026-10-04', 999, status: 'refunded'),
        s('2026-10-05', 999, status: 'cancelled'),
        s('2026-10-06', 0),
      ];
      for (final rate in [11.0, 0.0]) {
        final r = vatSummary(rows, rate: rate);
        expect(r.total.inferredVatOrders, 3);
        expect(r.months.map((m) => m.inferredVatOrders), [2, 1]);
        expect(r.total.orders, 4);
        expect(r.total.vat, 0);
        expect(r.total.sales, -10);
        expect(r.total.net, -10);
      }
      final stored = vatSummary([
        s('2026-10-01', 50, tax: 5),
        s('2026-10-02', -10, status: 'return_credit'),
      ], rate: 11);
      expect(stored.total.inferredVatOrders, 0);
      expect(stored.total.vat, 5);
    },
  );

  test('CSV cells and the BOM', () {
    expect(csvCell('a,b'), '"a,b"');
    expect(csvCell('=SUM(A1)'), "'=SUM(A1)");
    expect(csvCell('-5'), '-5');
    expect(
      toCsv(
        ['A', 'B'],
        [
          [1, 'x'],
        ],
      ).startsWith('﻿A,B\r\n1,x'),
      isTrue,
    );
    expect(csvNum(111.0), 111);
  });
  VatSale amount(
    double total, {
    String? code = 'JOD',
    int? places,
    double tax = 0,
    String status = 'completed',
  }) => (
    date: DateTime(2026, 11, 1),
    total: total,
    tax: tax,
    status: status,
    currencyCode: code,
    decimalPlaces: places,
  );

  test('JOD fractions and smallest credit survive exports and summary', () {
    expect(csvNum(1.234), 1.234);
    expect(csvNum(-0.001), -0.001);
    final r = vatSummary([
      amount(1.234, tax: 0.123),
      amount(-0.001, tax: -0.001, status: 'return_credit'),
    ], rate: 11);
    expect(r.total.sales, 1.233);
    expect(r.total.vat, 0.122);
    expect(r.total.net, 1.111);
    expect(r.total.orders, 1);
    expect(r.total.currencyCode, 'JOD');
    expect(vatIn(1.234, 11, decimalPlaces: 3), 0.122);
  });

  test(
    'credit-only report retains zero recorded tax, not an inferred refund',
    () {
      final r = vatSummary([amount(-0.001, status: 'return_credit')], rate: 11);
      expect(r.months, hasLength(1));
      expect(r.total.sales, -0.001);
      expect(r.total.vat, 0);
      expect(r.total.orders, 0);
    },
  );

  test('USD, zero-decimal LBP, snapshot precision and decimal ties', () {
    expect(vatSummary([amount(1.005, code: 'USD')], rate: 0).total.sales, 1.01);
    expect(
      vatSummary([
        amount(-1.005, code: 'USD', status: 'return_credit'),
      ], rate: 0).total.sales,
      -1.01,
    );
    expect(vatSummary([amount(111, code: 'LBP')], rate: 11).total.vat, 11);
    expect(
      vatSummary([
        amount(1.2345, code: 'CUSTOM', places: 4),
      ], rate: 0).total.sales,
      1.2345,
    );
    // Sum original decimal values before rounding, not binary-double drift.
    expect(
      vatSummary([
        amount(0.1, code: 'USD'),
        amount(0.905, code: 'USD'),
      ], rate: 0).total.sales,
      1.01,
    );
  });

  test(
    'inclusive VAT rounds decimal ratios once at signed minor-unit ties',
    () {
      expect(vatIn(0.045, 20, decimalPlaces: 3), 0.008);
      expect(vatIn(-0.045, 20, decimalPlaces: 3), -0.008);
      expect(vatIn(0.09, 20, decimalPlaces: 2), 0.02);
      expect(vatIn(-0.09, 20, decimalPlaces: 2), -0.02);
      expect(vatIn(1.025, 2.5, decimalPlaces: 2), 0.03);
      expect(vatIn(3, 20, decimalPlaces: 0), 1);
    },
  );

  test('incompatible and unidentified currency totals are rejected', () {
    for (final rows in [
      [amount(1), amount(1, code: 'USD')],
      [amount(1, code: null)],
      [amount(1, code: '')],
      [amount(1, code: 'UNKNOWN')],
      [amount(1, places: 9)],
      [amount(1, places: 2), amount(1, places: 3)],
    ]) {
      expect(() => vatSummary(rows, rate: 11), throwsStateError);
    }
    expect(csvNum(1.234567), 1.234567); // No legacy precision invented.
    expect(() => csvNum(double.nan), throwsArgumentError);
    expect(() => csvNum(double.infinity), throwsArgumentError);
    expect(
      vatSummary([
        amount(999, code: null, status: 'refunded'),
      ], rate: 11).months,
      isEmpty,
    );
  });
}
