/// Tax and exports for the shop's accountant - the same rules as the web
/// (src/features/reports/accounting.js) and the phone app.
///
/// VAT: prices include VAT, so a sale's VAT is the part of its total at
/// [rate]: total × rate / (100 + rate); a sale that recorded its own tax
/// counts that. Refunded sales don't count.
library;

import 'currency_utils.dart';
import 'money.dart';

/// Use a recorded precision first, then a known currency preset. Never assume
/// that an unidentified legacy amount is USD or has two decimal places.
int? accountingPlaces(String? code, int? snapshot) {
  if (code == null || code.trim().isEmpty) return null;
  if (snapshot != null) return snapshot >= 0 && snapshot <= 4 ? snapshot : null;
  return currencyPreset(code)?.decimalPlaces;
}

double vatIn(double total, double rate, {required int decimalPlaces}) =>
    rate > 0
        ? MoneyPrecision(decimalPlaces).includedPercentage(total, rate)
        : 0;

class VatMonth {
  VatMonth(this.key, this.currencyCode, this.decimalPlaces);
  final String key; // yyyy-MM
  final String currencyCode;
  final int decimalPlaces;
  double sales = 0;
  double vat = 0;
  int orders = 0;
  // Zero and missing historical tax are indistinguishable in the order model.
  // Count fallback use even at a zero rate; it is not proof of tax treatment.
  int inferredVatOrders = 0;
  double get net => MoneyPrecision(
    decimalPlaces,
  ).productSum([(quantity: 1, price: sales), (quantity: -1, price: vat)]);
}

typedef VatSale =
    ({
      DateTime date,
      double total,
      double tax,
      String status,
      String? currencyCode,
      int? decimalPlaces,
    });

/// Reject incompatible or unidentified units instead of presenting a false
/// grand total. The source rows remain available in the sales export.
({List<VatMonth> months, VatMonth total}) vatSummary(
  List<VatSale> sales, {
  required double rate,
}) {
  final included =
      sales
          .where((s) => s.status != 'refunded' && s.status != 'cancelled')
          .toList();
  final units = <(String, int)>{};
  for (final s in included) {
    final places = accountingPlaces(s.currencyCode, s.decimalPlaces);
    if (places == null) throw StateError('Unidentified accounting currency');
    units.add((s.currencyCode!.trim().toUpperCase(), places));
  }
  if (units.length > 1) throw StateError('Incompatible accounting currencies');
  final (code, places) = units.isEmpty ? ('', 2) : units.single;
  final precision = MoneyPrecision(places);
  final months = <String, VatMonth>{};
  final amounts = <VatMonth, List<({double sales, double vat})>>{};
  final total = VatMonth('total', code, places);
  for (final s in included) {
    final key = '${s.date.year}-${s.date.month.toString().padLeft(2, '0')}';
    final inferred = s.status != 'return_credit' && s.tax == 0;
    final vat =
        s.status == 'return_credit' || s.tax != 0
            ? s.tax
            : vatIn(s.total, rate, decimalPlaces: places);
    final m = months.putIfAbsent(key, () => VatMonth(key, code, places));
    amounts.putIfAbsent(m, () => []).add((sales: s.total, vat: vat));
    if (s.status != 'return_credit') m.orders += 1;
    if (inferred) m.inferredVatOrders += 1;
    amounts.putIfAbsent(total, () => []).add((sales: s.total, vat: vat));
    if (s.status != 'return_credit') total.orders += 1;
    if (inferred) total.inferredVatOrders += 1;
  }
  for (final m in [...months.values, total]) {
    final entries = amounts[m] ?? [];
    m.sales = precision.productSum(
      entries.map((e) => (quantity: 1, price: e.sales)),
    );
    m.vat = precision.productSum(
      entries.map((e) => (quantity: 1, price: e.vat)),
    );
  }
  final list = months.values.toList()..sort((a, b) => a.key.compareTo(b.key));
  return (months: list, total: total);
}

/// A CSV cell: quoted when needed, safe from spreadsheet formulas.
String csvCell(Object? v) {
  var s = v == null ? '' : '$v';
  if (RegExp(r'^[=+\-@\t\r]').hasMatch(s) &&
      !RegExp(r'^-?\d+(\.\d+)?$').hasMatch(s)) {
    s = "'$s";
  }
  return RegExp(r'[",\n\r]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
}

/// CSV text with a BOM (so Excel reads Arabic).
String toCsv(List<Object?> header, List<List<Object?>> rows) =>
    '﻿${[header, ...rows].map((r) => r.map(csvCell).join(',')).join('\r\n')}\r\n';

String isoDay(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Export recorded numbers without discarding fractional units, including
/// quantities and legacy amounts whose currency precision is not known.
Object csvNum(double v) {
  if (!v.isFinite) throw ArgumentError('Invalid accounting amount');
  return v == v.roundToDouble() ? v.toInt() : v;
}
